//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation
//
//  PacketTunnelProvider.swift
//  YggdrasilTunnel—RetiOS's Yggdrasil network extension.
//
//  Runs the embedded yggdrasil-go engine (Yggdrasil.xcframework) inside a
//  Packet Tunnel Provider so the device gains a real Yggdrasil IPv6 presence
//  (split-tunnel, 0200::/7 only—normal traffic is untouched). RetiOS's
//  Reticulum stack then rides over that IPv6 exactly like any TCP/Backbone
//  interface—wire-compatible with Python RNS-over-Yggdrasil nodes.
//
//  Ported from the official yggdrasil-network/yggdrasil-ios PacketTunnelProvider
//  (BSD/MIT), adapted for RetiOS: the extension reads the config JSON straight
//  from the VPN profile's providerConfiguration and hands it to the engine.
//
import NetworkExtension
import ReticulumSwift
import UserNotifications
import Yggdrasil

class PacketTunnelProvider: NEPacketTunnelProvider {

  /// The embedded yggdrasil-go node (gomobile-bound).
  private var yggdrasil = MobileYggdrasil()
  /// Whether the engine started; it isn't queried otherwise.
  private var yggdrasilRunning = false

  /// The shared instance the app attaches to over the App Group socket (RI-09), and how its
  /// start went.
  private var instance: InstanceConnection?
  private var instanceStatus = "not started"
  /// The LXMF router that owns the user's delivery destination (RI-09 phase 2), and the timer
  /// that runs its schedule.
  private var messaging: BackgroundRouter?
  private var schedule: DispatchSourceTimer?
  /// Builds, hangs up and redials the gateways in order, so a short wake can't leave one
  /// connected through the next sleep.
  private let gatewayQueue = DispatchQueue(
    label: "dev.sprell.retios.gateways", qos: .userInitiated)

  // MARK: - Tunnel lifecycle

  override func startTunnel(
    options: [String: NSObject]?,
    completionHandler: @escaping (Error?) -> Void
  ) {
    let providerConfiguration = (protocolConfiguration as? NETunnelProviderProtocol)?
      .providerConfiguration
    let plan = SharedInstance.TunnelPlan(providerConfiguration: providerConfiguration)
    if plan.sharedInstance {
      startSharedInstance(
        interfaces: SharedInstance.interfaces(providerConfiguration: providerConfiguration))
    }
    guard plan.yggdrasil else {
      // The background node alone: a tunnel with no addresses or routes carries no traffic.
      setTunnelNetworkSettings(NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")) {
        completionHandler($0)
      }
      return
    }
    guard let configJSON = providerConfiguration?["json"] as? Data else {
      NSLog("YggdrasilTunnel: missing provider configuration JSON")
      completionHandler(YggdrasilTunnelError.missingConfiguration)
      return
    }

    // 1. Boot the Go node from the JSON config. The config disables the OS
    //    TUN (IfName none/dummy), so the engine creates only its userspace
    //    IPv6 layer—it is handed the real utun fd below via takeOverTUN().
    do {
      try yggdrasil.startJSON(configJSON)
    } catch {
      NSLog("YggdrasilTunnel: startJSON error: \(error.localizedDescription)")
      completionHandler(error)
      return
    }

    let address = yggdrasil.getAddressString()
    let subnet = yggdrasil.getSubnetString()
    NSLog("YggdrasilTunnel: node IPv6 \(address), subnet \(subnet)")

    // 2. Route only the Yggdrasil range (0200::/7) through this tunnel—a
    //    split tunnel, so normal device traffic is untouched.
    let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: address)
    let ipv6 = NEIPv6Settings(addresses: [address], networkPrefixLengths: [7])
    ipv6.includedRoutes = [NEIPv6Route(destinationAddress: "0200::", networkPrefixLength: 7)]
    settings.ipv6Settings = ipv6
    settings.mtu = NSNumber(value: yggdrasil.getMTU())

    setTunnelNetworkSettings(settings) { [weak self] error in
      guard let self else {
        completionHandler(nil)
        return
      }
      if let error {
        NSLog("YggdrasilTunnel: setTunnelNetworkSettings failed: \(error.localizedDescription)")
        completionHandler(error)
        return
      }
      // 3. Hand the live utun file descriptor to the engine so it
      //    reads/writes IPv6 packets on the system tunnel directly.
      guard let fd = self.tunnelFileDescriptor else {
        NSLog("YggdrasilTunnel: could not locate utun file descriptor")
        completionHandler(YggdrasilTunnelError.tunnelFileDescriptorNotFound)
        return
      }
      do {
        try self.yggdrasil.takeOverTUN(fd)
        self.yggdrasilRunning = true
        NSLog("YggdrasilTunnel: started")
        completionHandler(nil)
      } catch {
        NSLog("YggdrasilTunnel: takeOverTUN failed: \(error.localizedDescription)")
        completionHandler(error)
      }
    }
  }

  override func stopTunnel(
    with reason: NEProviderStopReason,
    completionHandler: @escaping () -> Void
  ) {
    NSLog("YggdrasilTunnel: stopping (reason \(reason.rawValue))")
    if yggdrasilRunning { try? yggdrasil.stop() }
    yggdrasilRunning = false
    schedule?.cancel()
    schedule = nil
    messaging = nil
    instance?.stop()
    instance = nil
    super.stopTunnel(with: reason, completionHandler: completionHandler)
  }

  // MARK: - Sleep

  /// Hangs up the gateways, whose mesh traffic keeps the phone awake (RI-09).
  ///
  /// Yggdrasil's peers stay connected.
  override func sleep(completionHandler: @escaping () -> Void) {
    let messaging = messaging
    gatewayQueue.async {
      messaging?.sleep()
      completionHandler()
    }
  }

  /// Also run when the app opens, which can come before iOS calls this, or without it.
  override func wake() {
    let (messaging, schedule) = (messaging, schedule)
    gatewayQueue.async {
      guard messaging?.wake() == true else { return }
      // Announce and sync now: a short wake can end before the next minute's turn.
      schedule?.schedule(deadline: .now(), repeating: 60)
    }
  }

  // MARK: - Status IPC (app ⇄ extension)

  override func handleAppMessage(
    _ messageData: Data,
    completionHandler: ((Data?) -> Void)? = nil
  ) {
    if let request = try? JSONDecoder().decode(BackgroundMessaging.Request.self, from: messageData)
    {
      if request == .wake { wake() }
      let reply = messaging?.handle(request) ?? .notRunning
      completionHandler?(try? JSONEncoder().encode(reply))
      return
    }
    let request = String(data: messageData, encoding: .utf8)
    if request == "instance" {
      // The footprint counts against the extension's limit, about 50 MiB (RI-09 step 7).
      let footprint = Self.footprint().map { String(format: "; %.1f MB", Double($0) / 1e6) } ?? ""
      let sleeps = "; slept \(messaging?.sleeps ?? 0)x"
      completionHandler?((instanceStatus + footprint + sleeps).data(using: .utf8))
      return
    }
    // The engine answers only once it runs.
    guard yggdrasilRunning else {
      completionHandler?(nil)
      return
    }
    switch request {
    case "address":
      completionHandler?(yggdrasil.getAddressString().data(using: .utf8))
    case "subnet":
      completionHandler?(yggdrasil.getSubnetString().data(using: .utf8))
    case "publickey":
      completionHandler?(yggdrasil.getPublicKeyString().data(using: .utf8))
    case "peers":
      completionHandler?(yggdrasil.getPeersJSON().data(using: .utf8))
    case "retry":
      yggdrasil.retryPeersNow()
      completionHandler?("ok".data(using: .utf8))
    default:
      completionHandler?(nil)
    }
  }
}

extension PacketTunnelProvider {
  /// This process's physical footprint, the figure jetsam compares with the limit.
  fileprivate static func footprint() -> UInt64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : nil
  }

  /// Starts the shared instance before the engine, so a bad Yggdrasil config can't stop it,
  /// then brings up the interfaces the app put in the profile.
  fileprivate func startSharedInstance(interfaces: [ReticulumConfig.InterfaceConfig]) {
    guard instance == nil else { return }
    guard let container = SharedInstance.container else {
      instanceStatus = "no App Group container"
      NSLog("YggdrasilTunnel: shared instance: \(instanceStatus)")
      return
    }
    let paths = SharedInstance.paths(in: container)
    do {
      let connection = try InstanceConnection.attach(
        configDirectory: paths.configDirectory, synthesizeInterfaces: false,
        localSocketPath: paths.socketPath)
      instance = connection
      instanceStatus = "\(connection.role)"
      // The defaults suit a desktop router: a busy day's packet hashes alone would pass the
      // extension's 50 MiB. These still cover hours of a phone's traffic, in about 6 MB.
      connection.reticulum.transport.hashlistMaxSize = 48_000
      connection.reticulum.transport.pathRequestCacheCap = 4_000
      startMessaging(on: connection.reticulum, in: container)
      // Each start waits for its first dial, so keep them off the tunnel's start. One block
      // that can't be built doesn't stop the others.
      gatewayQueue.async {
        for block in interfaces {
          var config = ReticulumConfig.parse("")
          config.interfaces = [block]
          do {
            try connection.reticulum.synthesizeInterfaces(from: config)
          } catch {
            NSLog("YggdrasilTunnel: interface \(block.name) failed: \(error)")
          }
        }
      }
    } catch {
      instanceStatus = "attach failed: \(error)"
    }
    NSLog("YggdrasilTunnel: shared instance \(instanceStatus) at \(paths.socketPath)")
  }

  /// Starts the LXMF router, which waits for the app's identity copy, and its schedule.
  fileprivate func startMessaging(on reticulum: Reticulum, in container: URL) {
    let paths = BackgroundMessaging.paths(in: container)
    let node = BackgroundRouter(
      transport: reticulum.transport, paths: paths,
      chats: ChatHolder(reticulum: reticulum, directory: paths.chats))
    node.notify = { sender, preview, peerHash in
      UNUserNotificationCenter.current().add(
        BackgroundMessaging.messageNotification(
          senderName: sender, preview: preview, peerHash: peerHash))
    }
    node.missedCall = {
      UNUserNotificationCenter.current().add(BackgroundMessaging.missedCallNotification())
    }
    node.reload()
    messaging = node
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    // Soon after start for the first announce, then each minute.
    timer.schedule(deadline: .now() + 5, repeating: 60)
    timer.setEventHandler { [weak node] in
      guard let node else { return }
      for work in node.due(online: node.onlineGateways, now: Date()) {
        _ = node.handle(work == .announce ? .announce : .sync)
      }
      node.chats?.redial()
    }
    timer.resume()
    schedule = timer
  }
}

enum YggdrasilTunnelError: LocalizedError {
  case missingConfiguration
  case tunnelFileDescriptorNotFound

  var errorDescription: String? {
    switch self {
    case .missingConfiguration:
      return "Yggdrasil tunnel configuration was missing or invalid."
    case .tunnelFileDescriptorNotFound:
      return "Could not obtain the tunnel file descriptor from the system."
    }
  }
}

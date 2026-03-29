//
//  OscopeApp.swift
//  Wave Studio
//
//  Created by lele li on 2026/1/6.
//

import SwiftUI
import AVFoundation
import UIKit

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.shared.currentMask
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // 保证后台录音/监听
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, options: [.allowBluetoothA2DP, .allowBluetoothHFP, .mixWithOthers])
            try session.setMode(.videoRecording)
            try session.setActive(true)
        } catch {
            print("后台录音/监听 session 配置失败: \(error)")
        }
    }

    func applicationWillEnterForeground(_ application: UIApplication) {
        // 前台时也保证 session 激活
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, options: [.allowBluetoothA2DP, .allowBluetoothHFP, .mixWithOthers])
            try session.setMode(.videoRecording)
            try session.setActive(true)
        } catch {
            print("前台 session 配置失败: \(error)")
        }
    }
}

@main
struct OscopeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    // 常亮显示：录音或监听时自动保持屏幕常亮
                    UIApplication.shared.isIdleTimerDisabled = true
                }
        }
    }
}

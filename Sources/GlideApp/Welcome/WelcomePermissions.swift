import SwiftUI

struct WelcomePermissions: View {
    var model: WelcomeModel

    var body: some View {
        VStack(spacing: 12) {
            Text("Four switches").font(.title.bold())
            VStack(spacing: 4) {
                ForEach(WelcomePermission.allCases) { one in
                    WelcomePermissionRow(permission: one, isGranted: model.granted.contains(one)) { await model.allow(one) }
                }
            }
            Spacer(minLength: 0)
            if model.missing.isEmpty {
                Button("Continue", action: model.next).buttonStyle(WelcomeButtonStyle(isMain: true)).keyboardShortcut(.defaultAction)
            } else {
                Button("Later", action: model.next).buttonStyle(WelcomeButtonStyle())
            }
        }
    }
}

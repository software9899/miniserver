import Foundation
@main enum ResetTestAccount {
    static func main() {
        guard CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--reset-w-natchapon" else { print("Usage: reset-test-account --reset-w-natchapon"); exit(2) }
        do {
            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MiniServe/customer-portal")
            let store = try PortalStore(root:root)
            try store.resetTestAccount(email:"w.natchapon@gmail.com")
            print("Removed test account w.natchapon@gmail.com and its active sessions, orders, subscription and sites. A private recovery backup was saved beside customer-portal.")
        } catch let error as PortalFailure { print(error.message); exit(1) }
        catch { print(error.localizedDescription); exit(1) }
    }
}

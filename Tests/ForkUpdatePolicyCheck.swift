@main
struct ForkUpdatePolicyCheck {
    static func main() {
        precondition(!ForkUpdatePolicy.allowsUpstreamUpdates)
        print("Upstream update checks and installation are disabled for the fork.")
    }
}

import EchoLibraryCore

#if MY_RULES
import MyRules
#endif

/// The rules for a music folder. See docs/development.md, "Your own rules".
enum Rules {
    static func make(for folder: String) -> LibraryRules {
        #if MY_RULES
        return myRules(for: folder) ?? NoRules()
        #else
        return NoRules()
        #endif
    }
}

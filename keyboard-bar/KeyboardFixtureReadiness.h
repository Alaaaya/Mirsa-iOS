// Test-only live UIKit readiness inputs. No production code includes this file.
typedef struct {
    int applicationActive, sceneActive, notSuspended;
    int firstResponder, activeField, accessoryOwned;
    int keyboardWindow, accessoryVisible, keyboardVisible;
} KBFixtureReadiness;
static inline int KBFixtureKeyboardReady(KBFixtureReadiness state) {
    return state.applicationActive && state.sceneActive && state.notSuspended &&
        state.firstResponder && state.activeField && state.accessoryOwned &&
        state.keyboardWindow && state.accessoryVisible && state.keyboardVisible;
}

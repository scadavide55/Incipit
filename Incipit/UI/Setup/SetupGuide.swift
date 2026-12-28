import Foundation
import Observation

/// Where the user is in the first-launch guide, remembered so that an interrupted
/// setup resumes where it stopped.
@MainActor
@Observable
final class SetupGuide {
    enum Step: Int {
        case welcome, choose, download
    }

    /// The models offered on the second step, recommended first.
    static let offered = ["gpt2-xl", "smollm2-1.7b", "gpt2-small"]

    var isPresented = false
    var step: Step { didSet { defaults.set(step.rawValue, forKey: "setupStep") } }
    /// The model being set up, by key.
    var chosenKey: String? { didSet { defaults.set(chosenKey, forKey: "setupModel") } }
    private(set) var isDone: Bool { didSet { defaults.set(isDone, forKey: "setupDone") } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = AppPaths.defaults) {
        self.defaults = defaults
        step = Step(rawValue: defaults.integer(forKey: "setupStep")) ?? .welcome
        chosenKey = defaults.string(forKey: "setupModel")
        isDone = defaults.bool(forKey: "setupDone")
    }

    func presentIfNeeded() {
        if !isDone { isPresented = true }
    }

    /// From the Help menu: a finished guide starts over.
    func present() {
        if isDone {
            step = .welcome
            chosenKey = nil
        }
        isPresented = true
    }

    /// Finished or skipped.
    func finish() {
        isDone = true
        isPresented = false
        step = .welcome
        chosenKey = nil
    }
}

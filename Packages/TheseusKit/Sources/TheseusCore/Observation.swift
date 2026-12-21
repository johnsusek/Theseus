import Observation

/// Runs `apply` now, and again after any observable value it read changes, for as long as `owner` lives. With a `coalescing` delay,
/// the next pass waits that long after the first change, and every change in between joins it.
/// AppKit has no binding to `@Observable`, so views are pushed their model's changes from here.
@MainActor
public func keepCurrent<Owner: AnyObject & Sendable>(_ owner: Owner, coalescing delay: Duration = .zero, _ apply: @escaping @MainActor (Owner) -> Void) {
  withObservationTracking {
    apply(owner)
  } onChange: { [weak owner] in
    // `onChange` runs before the value is set, so the next pass waits for the change to finish.
    Task { @MainActor in
      if delay > .zero {
        do {
          try await Task.sleep(for: delay)
        } catch {
          return
        }
      }

      guard let owner else { return }

      keepCurrent(owner, coalescing: delay, apply)
    }
  }
}

/// Calls `tick` once a second for as long as `owner` lives, until the task is cancelled.
@MainActor
public func everySecond<Owner: AnyObject & Sendable>(_ owner: Owner, _ tick: @escaping @MainActor (Owner) -> Void) -> Task<Void, Never> {
  Task { [weak owner] in
    while !Task.isCancelled {
      do {
        try await Task.sleep(for: .seconds(1))
      } catch {
        return
      }

      guard let owner, !Task.isCancelled else { return }

      tick(owner)
    }
  }
}

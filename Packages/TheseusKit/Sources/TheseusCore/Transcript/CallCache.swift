import ClaudeWorkspace

/// A call's input is fixed once its frame arrives, so what it shows changes only with its result and how it is shown.
struct CallCache {
  struct CallState: Equatable {
    var hasResult: Bool
    var isError: Bool
    var nonExecution: String?

    init(_ call: ToolCall) {
      hasResult = call.result != nil
      isError = call.isError
      nonExecution = call.nonExecution
    }
  }

  struct RowKey: Equatable {
    var call: CallState
    var level: TranscriptLevel
    var isOpen: Bool
    var isPending: Bool
    var isRunning: Bool
    var agent: TranscriptBuilder.AgentState?
  }

  struct DetailKey: Equatable {
    var call: CallState
    var isUnfolded: Bool
  }

  let rows = KeyedMemo<String, RowKey, ToolRow>()
  let details = KeyedMemo<String, DetailKey, [DetailBlock]>()
}

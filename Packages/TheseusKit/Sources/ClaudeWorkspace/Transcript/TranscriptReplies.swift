import ClaudeEngine

extension Transcript {
  /// The replies among `range` of the messages, newest first. A subagent's messages go to its task, so every reply here is the
  /// conversation's own; in a subagent's transcript, they are the subagent's.
  func replies(in range: Range<Int>) -> some Sequence<(message: Message, reply: AssistantMessage)> {
    messages[range].reversed().lazy.compactMap { message in
      guard case .assistant(let reply) = message.kind else { return nil }

      return (message, reply)
    }
  }

  /// The newest reply a model wrote whose message passes `match`, leaving out those the CLI writes itself, such as an error it
  /// reports as a reply.
  public func lastReply(where match: (Message) -> Bool = { _ in true }) -> (message: Message, reply: AssistantMessage)? {
    replies(in: messages.indices).first { $0.reply.message.model != "<synthetic>" && match($0.message) }
  }
}

# ``TheseusRenderer``

Turn transcripts, markdown and code into the attributed text Theseus draws.

## Overview

TheseusRenderer sets a conversation's transcript as TextKit 2 text. Each `TranscriptElement` from TheseusCore becomes paragraphs of `NSAttributedString`, with attributes that tell the layout what to draw behind them: prompt bubbles, code blocks, diff lines, group borders, quote bars and rules.

- ``TranscriptRenderer`` renders one element. An ``AttachmentSource`` you supply makes the views its text holds, such as cards, timers and images.
- ``TranscriptText`` keeps a text storage in step with a list of elements and rewrites only what changed, so a streaming reply rewrites only its tail.
- ``CodeHighlighter`` colors code with highlight.js in JavaScriptCore, and ``ModText`` sets markdown and code for a mod's pane.
- ``Decoration`` describes what the layout draws behind a paragraph, carried in the text as a ``DecorationValue``.

## Topics

### Rendering Transcripts

- ``TranscriptRenderer``
- ``TranscriptText``
- ``AttachmentSource``
- ``RunningMark``
- ``RenderStyle``

### Paragraph Decorations

- ``Decoration``
- ``DecorationValue``
- ``CodeBlockValue``

### Fonts and Settings

- ``TranscriptStyle``
- ``TranscriptSettings``

### Code and Markdown

- ``CodeHighlighter``
- ``ModText``

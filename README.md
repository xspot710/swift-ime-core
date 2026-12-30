# Swift IME Core · 中文連續輸入引擎

How do you decide where one character ends and the next begins? This Swift package ranks possible readings of a sequence of keystrokes. It includes a small command-line demo and an editable composition model extracted from a personal iPhone keyboard project.

同一串 `abcd`，可以整串查出「妳」，也可以切成 `ab + cd` 得到「你好」。這份範例讓兩種解讀同時存在，用候選排序決定先顯示哪一個。

| Mode | Leading result | Why |
| --- | --- | --- |
| Smart · 連續輸入 | **你好** | `ab` 與 `cd` 各自有對應字，示例詞頻讓整個詞組得分較高。 |
| Traditional · 精確查碼 | **妳** | `abcd` 在示例字典中有完整對應。 |

## Run the comparison

Use Swift 5.9 or later on macOS 13+ with the system SQLite library. Run from the repository root.

```sh
swift run ime-demo
swift run ime-demo efgh
swift test
```

The [demo](Sources/ime-demo/main.swift) uses five hand-written code entries. The examples only illustrate segmentation and ranking. They do not represent a typing-speed benchmark. No keyboard installation, external dictionary, account or network connection is required.

## How it works

1. [Lexicon](Sources/InputCore/Lexicon.swift) indexes code prefixes in a trie. Candidate paths can end at different positions in the same input.
2. [Engine](Sources/InputCore/Engine.swift) uses a bounded beam search to compare exact, abbreviated and corrected segments. Context, word frequency and manually locked ranges affect ranking.
3. [Composition](Sources/InputCore/Composition.swift) keeps the caret, pause hints, manual boundaries and corrected segments consistent after a mid-string edit.
4. [LexiconDatabase](Sources/InputCore/LexiconDatabase.swift) and [PersonalStore](Sources/InputCore/PersonalStore.swift) separate the lexicon from optional learned preferences. The CLI never writes a personal store.

## What to test

[Engine tests](Tests/InputCoreTests/EngineTests.swift) cover exact-match priority, fuzzy corrections, cancellation, SQLite persistence and replacement. [Composition tests](Tests/InputCoreTests/CompositionTests.swift) cover manual boundaries, pauses and edits that move or invalidate a locked segment.

公開版只包含 Swift 核心、示範程式與自製測試資料。原本的 iOS 鍵盤介面、使用者輸入紀錄、商用碼表和第三方詞庫都未收錄。可透過 `LexiconData` 建立自己的測試字典。

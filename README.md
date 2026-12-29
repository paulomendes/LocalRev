# LocalRev

Review what Claude Code changed on your Mac, before you push anything.

LocalRev is a native macOS app that shows the changes of a local git repository side by side, like Xcode does. Comment on
a line or a range of lines, and the comment goes straight to your open Claude Code session. Claude's answer shows up right
below.

![LocalRev showing a side-by-side diff with three numbered comments](screenshot.png)

## What it does

- Lists every added, changed, renamed and deleted file, and compares the working copy with the last commit, or your
  branch with the one it started from.
- Shows all changed files in one list, like GitHub, where you can collapse each one. Opens a file in a tab of its own, with
  only its changes or the whole file.
- Works with any git repository and any programming language, and colors the code like Xcode 27, with the font from your
  Xcode settings.
- Goes to the definition of a function, type or variable, also in files that did not change.
- Finds text in the open file or in every changed file.
- Marks files as viewed, like GitHub, and takes the mark away when a file changes again.
- Numbers every comment and sends its file and line, or range of lines, along, so each answer lands in the right place.
- Sends a comment right away, or banks it so you can send all of them together at the end.
- Works without Claude Code too, as a plain diff viewer.

## Install

You need macOS 26.7 or later, Xcode 27, and [Claude Code](https://code.claude.com/docs).

1. Clone the repository and open the project:

   ```bash
   git clone https://github.com/paulomendes/LocalRev.git
   cd LocalRev
   open LocalRev.xcodeproj
   ```

2. In Xcode, build it with **Product > Build** (⌘B).

3. Back in the terminal, install the app and the Claude Code command:

   ```bash
   ./install.sh
   ```

   This copies the app to `~/Applications/LocalRev.app` and adds the `/local-rev` command for all your projects, in
   `~/.claude/skills/local-rev/SKILL.md`.

4. Start a new Claude Code session and type `/local-rev`. If the command is not listed, check that the file from step 3
   exists.

To update, run `git pull`, then repeat steps 2 and 3.

## Use it with Claude Code

1. In a session inside a git repository, run `/local-rev`. The review window opens on that repository.
2. Hover a line and press its plus button, or drag the button over several lines to comment on all of them. Ask for a
   change or an explanation.
3. Press **Send to Claude Code** to send that comment now, or **Bank It** to keep it for later. The button at the top right
   sends everything you banked.
4. Claude answers under each comment, by its number. Press **Reply** to continue the conversation.

The **All Files** tab has every changed file below each other. Click a file in the sidebar to scroll to it, and press the
arrow in its header to collapse it. Double-click a file in the sidebar, or its header, to open it in its own tab. A tab
starts with only the changes, and **Whole File** above the code shows the rest. In both places, click a row such as
"34 unchanged lines" to show just those.

Check **Viewed** next to a file, in the sidebar or above the code, once you have reviewed it. Its name is then dimmed and struck
through, and it collapses in **All Files**. When the file changes again, the mark goes away, so you always see what is left to review. Committing the same text
keeps it. Uncheck it to take the mark back, or **Clear All** below the file list to clear the marks of the
comparison on screen. **Review > Clear Viewed Marks of All Comparisons** clears the others too.

Comments go to the session that ran `/local-rev`. When Claude is busy, they wait until it finishes. Closing the window
ends the review.

To use it alone, open LocalRev from `~/Applications` and pick a repository. You can bank comments there, and send them once
you run `/local-rev` in that repository.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘↩ | Bank the comment you are writing |
| ⇧⌘↩ | Send the comment you are writing |
| ⇧⌘S | Send all banked comments |
| ⌘-click a file name | Open the file in your editor (also in its context menu) |
| ⌘-click a name in the code | Go to its definition, anywhere in the repository |
| ⌃⌘← / ⌃⌘→ | Go back, or forward again |
| ⌘1 | Go to the All Files tab |
| ⇧⌘] / ⇧⌘[ | Next or previous tab |
| ⌘W / ⇧⌘W | Close the tab, or the window |
| ⇧⌘E | Show the whole file, or only its changes |
| ⌘F | Find in the file of the tab, or in every file from All Files (↩ or ⌘G for the next match, ⇧⌘G for the previous one) |
| ⇧⌘F | Search every file of the change, including removed lines |
| ⌘+ / ⌘- / ⌘0 | Larger, smaller or original font size |
| ⌃⌘↓ / ⌃⌘↑ | Next or previous change |
| ⌥⌘↓ / ⌥⌘↑ | Next or previous file |
| ⇧⌘R | Mark the open file as viewed, or not viewed |
| ⌘R | Refresh |
| ⌘O | Open a repository |

Settings (⌘,) has the theme, the colors of the changes, and the editor that opens your files. LocalRev finds Xcode, Visual
Studio Code, Cursor, Windsurf, Zed, Sublime Text, Android Studio and the JetBrains editors by itself and opens them at the
right line. You can also choose any other app, or give a command with `{file}` and `{line}`, such as
`emacsclient -n +{line} {file}`.

## How it works

The app's binary is also a command line tool, and `/local-rev` tells Claude how to use it:

- `LocalRev open` opens the window.
- `LocalRev wait` runs in the background and exits when you send comments. That wakes the session, with the comments as the
  command's output.
- `LocalRev reply <number>` puts Claude's answer under the comment. Claude then starts `wait` again.

The app and the tool talk through files in `~/Library/Application Support/LocalRev`, so nothing is lost while either one is
not running. LocalRev itself sends nothing over the network: your comments reach Claude through your Claude Code session.

## Uninstall

```bash
rm -r ~/Applications/LocalRev.app ~/.claude/skills/local-rev ~/Library/Application\ Support/LocalRev
```

## Known limits

- ⌘-click finds definitions by how the code is written, without a compiler. When it can't tell which one is meant, it lists
  them. It doesn't find names from system frameworks or packages outside the repository. In a language it has no rules
  for, it tries the ones of all the others.
- Xcode 27 stores no file with its default colors, so LocalRev uses values measured on screen. A theme customized for a
  single workspace is not picked up.
- There is no ready-made download yet, so you have to build it in Xcode.

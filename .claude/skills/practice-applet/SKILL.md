---
name: practice-applet
description: Test and improve the Mac skills (theseus:applet-design and theseus:mac-assed-mac-app) by building a practice applet, taking John's critique, and turning what it teaches into skill rules. Use when John asks to practice or exercise the Mac or applet skills, or asks for another random applet idea.
---

# Practice applet

Each round builds one small applet from a random idea to find what the Mac skills miss. The improved skills are the result; the applet is practice.

## 1. Build

1. Pick an idea yourself. Make it a real task that some people do often, and unlike earlier rounds in both subject and kind of UI (a timer, a canvas, a calculator, a comparison, a log), so that it reaches rules they did not.
2. Load `theseus:applet-design` and follow it as written. Where a rule gets in the way or says nothing, note it for step 3.
3. Build it in its own `applets/<name>/` folder at the project root, with realistic sample data. Add that folder to `.git/info/exclude` so it stays out of commits. Skip the prior-art search and the clarifying questions.
4. Open it with `show_applet`. If it stops on its approval page, ask John to click Open and check "Let Claude read and control this applet", then wait.
5. Do the skill's runtime check and its trial by a user, and fix the bugs they find.

## 2. Critique

Tell John in a line or two what the applet does, then list the weak spots you still see, the trial's open problems and what is untested. Ask for his critique. Fix what he asks for and check it on screen, and repeat until he says he is happy with it.

## 3. Update the skills

1. List the lessons from the round: rules that were missing, wrong, unclear or ignored. Each has to apply to applets other than this one. If a rule was there and you broke it, make the rule clearer instead of adding another.
2. Show John the list and add only the lessons he picks.
3. Edit the sources in `Packages/TheseusKit/Sources/ClaudeWorkspace/Plugin/theseus/skills/`, not the installed copies. Put a rule in both skills when it holds for apps and applets, under the same id. Never renumber an existing id.
4. Finish with the `finish` skill. New sessions get the rules after the next install; until then, read the edited sources in later rounds.

## 4. Next round

Start again at step 1 with a new idea when John says to.

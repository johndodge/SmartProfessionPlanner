# SmartProfessionPlannerRelease

The public copy of the addon **Smart Profession Planner** (GitHub `johndodge/SmartProfessionPlanner`, CurseForge project `1875592`). The repo root IS the addon (`.toc` at the top), so CurseForge's packager finds it. The working project is `..\SmartProfessionPlanner` (script, tests, docs); its `addon\` folder is what the game loads.

## Releasing a new version (same flow as `..\ModMenuMod\CLAUDE.md`)

1. In `..\SmartProfessionPlanner`: tests pass (`py -m pytest`), change committed, `## Version:` in `addon\SmartProfessionPlanner.toc` bumped.
2. Copy `..\SmartProfessionPlanner\addon\*` over this folder (keep `.git`, `.pkgmeta`, `CHANGELOG.md`, `CURSEFORGE.md`, `README.md`, `LICENSE.txt`, `.gitignore`, `CLAUDE.md`, `tools`). Remove files deleted in the addon.
3. Add a `CHANGELOG.md` entry at the top for that version (plain words, only what the player sees). Update `CURSEFORGE.md` if features changed; John pastes it into the CurseForge Description tab by hand.
4. Commit and `git push`. Then an annotated tag: `git tag -a SmartProfessionPlanner-<version>-beta -m "<same wording as the changelog>"` and `git push origin <tag>`. The tag push is what CurseForge builds from. A tag with `beta` makes a beta file.
5. Ask John before pushing: the repo is public.
6. `py tools\build_zip.py` makes `dist\SmartProfessionPlanner-<version>.zip` for a manual upload (forward-slash paths, honours `.pkgmeta`; `dist` is not in git).

## How the first release went (2026-12-14) and what to know

- **Logo:** `..\SmartProfessionPlanner\docs\logo\logo.png`, drawn by `tools\make_logo.py` there. Not shipped in the addon.
- **GitHub:** created with `gh repo create johndodge/SmartProfessionPlanner --public --source . --push`.
- **CurseForge project:** John made it in the author console (Class Addons). Tabs: Description, General, License, Files, Source, Media, Members. In the **Source** tab he set the repo URL.
- **Webhook:** GitHub repo > Settings > Webhooks. Payload URL `https://www.curseforge.com/api/projects/<project number>/package?token=<token>`, content type `application/x-www-form-urlencoded`, Secret empty, "Just the push event", Active.
  - The token is an **account** token, not per project. John's CurseForge user settings list it as "Github Hook". The old project's webhook uses the same one, so only the project number in the URL changes.
  - Never write the token in a file, commit or chat. To check a hook without printing it: `gh api repos/johndodge/SmartProfessionPlanner/hooks --jq '.[] | {active, events, host: (.config.url | split("?")[0])}'`.
- **The 403:** the first tag push got `403 "You do not have permission to create packager requests for this project"` (error 1016), because the project was brand new: the author console said "Until approved by a Moderator... its files will not synchronize". Cause not proven; the token and webhook were right. See why a delivery failed: `gh api repos/<repo>/hooks/<hook id>/deliveries/<delivery id> --jq .response.payload` (the response, not the URL).
- **What fixed it:** John uploaded a zip by hand (Files tab > Add File). Some time later the project let builds through and the beta file from the tag push showed up too. Which of the two (upload or waiting) did it is **unproven**. If it happens again: upload a zip by hand, wait, then re-send the build with a tag push, or `curl -X POST -d '' "<webhook url>"`. `{"success":true}` means accepted, not built. Check the project log in the author console.
- **Data.lua licence:** `planner\Data.lua` is built from Forever Companion and Questie data. John chose to publish it (2026-12-14) and credit both authors (README and description). Their licences were not checked.

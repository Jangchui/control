---
description: Low-memory guardrails for running agy, Flutter, and Gradle on this ~8 GiB RAM workstation.
---

# Low-Memory Session Guardrails

This machine has ~7.6 GiB RAM (2 GiB swap) and 16 CPU cores. Follow these rules in every session so `agy` stays responsive:

1. **No parallel heavy work**: Do not launch parallel subagents, `run_workflow` fan-outs, concurrent builds, or simultaneous emulator/GUI sessions.
2. **Bound test concurrency**: Always run `flutter test -j 2` (or `-j 1`), never default unthrottled concurrency (`16` cores).
3. **Keep Gradle/Android lightweight**: Keep `android/gradle.properties` capped (`-Xmx2G`, `org.gradle.daemon=false`, `org.gradle.workers.max=2`). If a Gradle daemon is ever started, stop it with `./android/gradlew --stop`.
4. **Keep `agy` context lean**:
   - Read targeted line ranges (`StartLine`/`EndLine`) rather than whole large files.
   - Avoid streaming huge command outputs; pipe/filter noisy output.
   - Remind the user to run `/compact` or `/clear` before a session grows large.

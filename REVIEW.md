# Review rules

Apply a rule only when its trigger matches the diff.

## Call audio mode on phones like the Redmi (HyperOS)
- **Trigger:** a diff that touches `setMode`, `MODE_CALL_REDIRECT`, `explicitTx`, `enforce`, `checkRoute`, the mic mute or
  the voice volume in `android/app/src/main/java/app/ibridge/call/helper/CallHelper.kt`.
- **Rule:** a phone with `explicitTx` set must never relay in MODE_CALL_REDIRECT, and nothing may take that mode again
  after `checkRoute` gave it back. HyperOS treats the mode as call screening and turns the iPhone's voice down whenever
  the far side makes sound (27–38 % of speech lost against 6–7.5 %). Phones without `explicitTx` (the Galaxy) keep
  REDIRECT.
- **Check before merging:** the probe's `early` test on the Redmi with the far microphone open, one placed and one
  received call (`.claude/skills/verify` §2c): a steady level and under 10 % lost.
- **Why it is here:** found 2026-12-03 after the user reported the Redmi side's voice as "5 %" and not understandable;
  confirmed fixed by the user on real calls the same day. Evidence: `docs/notes/hyperos-call-helper.md` §7.

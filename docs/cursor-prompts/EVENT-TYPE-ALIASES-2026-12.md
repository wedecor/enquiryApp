# Cursor prompt — event type aliases (We Decor Enquiries + website)

Two repos. **Enquiries:** this one (Functions `functions/src/` asia-south1, Flutter `lib/`, tests `functions/test/`, scripts `scripts/`). **Website:** `~/Desktop/wedecorwebsite` (Next.js 15, `lib/services/leads/`, `components/contact/`, vitest in `tests/unit/`).

Follows `WEBSITE-ATTRIBUTION-2026-12.md`, which is already merged into `feat/website-attribution` in both repos. Branch `feat/event-type-aliases` from that branch in each repo. Read the whole prompt first. Don't ask me questions — follow existing patterns and list your choices in the summary. **Do not deploy, do not push, do not rewrite git history, do not touch EventOS files.** One commit per item.

The problem, already verified — don't re-derive it:

- `filterEventTypeOptions` in the website (`lib/services/leads/eventTypeOptions.ts`) is a plain substring match on label and value. Typing `walima` finds nothing for **Valima**, `mehndi` finds nothing for **Mehendi**, `godh bharai` finds nothing for **Baby Shower**.
- `EventTypeCombobox` then offers the typed text as a free-text row, `matchEventType` in `functions/src/websiteLeads.ts` fails to match it, and the enquiry is filed under **Others** with `Event type on website: walima` appended to the notes.
- So nothing is lost, but anything with a regional or transliteration variant is mis-categorised. Our event types are full of them.

---

## 1. `aliases` on each event type

Firestore, `dropdowns/event_types/items/{id}`: add an optional `aliases: string[]`.

- `loadEventTypes()` in `functions/src/websiteLeads.ts` reads it and includes it on `EventTypeOption` (`aliases?: string[]`, lowercased and trimmed on read, empty array when absent). Keep the existing `active` / `order` handling.
- `matchEventType()` matches an alias the same way it matches a value or label — slug both sides, so `godh bharai` and `godh_bharai` both resolve.
- `websiteFormOptions` returns aliases with each option.
- `DEFAULT_EVENT_TYPES` in the same file gets aliases for the six built-ins where they apply.

Tests in `functions/test/`: an alias resolves to its canonical type; an alias on an inactive item does not; an unknown word still falls to Others with the note; aliases are case- and whitespace-insensitive.

## 2. Seed script

`scripts/migrations/2026_12_event_type_aliases.ts`, dry-run by default with `--apply`, using the existing `scripts/lib/adminApp.ts` helper. Merges aliases onto existing items without touching `label`, `value`, `active` or `order`. Re-runnable. Prints every change in dry-run.

| Canonical | Aliases |
|---|---|
| `valima` | walima, waleema, valimah |
| `mehendi` | mehndi, mehandi, henna |
| `nikah` | nikaah, nikkah |
| `aqiqah` | akika, aqeeqa, aqeeqah |
| `haldi` | halad, pithi, turmeric |
| `baby_shower` | seemantham, godh bharai, godbharai, valaikappu, shrimantham |
| `naming_ceremony` | namakaran, cradle ceremony, barsa |
| `annaprashan` | annaprasana, rice ceremony |
| `half_saree` | langa voni, ritu kala samskara, pattu langa |
| `house_warming` | griha pravesh, grihapravesham, housewarming |
| `thread_ceremony` | upanayanam, janeu, munji |
| `mundan_ceremony` | mundan, chudakarana |
| `baat_pakki` | baat pakki, batpakki |
| `roka` | rokha, roka ceremony |

`housewarming` as an alias of `house_warming` is deliberate — it permanently fixes the drift we patched by hand in the previous branch.

## 3. Autocomplete matches aliases but never lists them

Website repo.

- `filterEventTypeOptions` matches against aliases as well as label and value. **Aliases are never rendered as their own rows** — 44 options must not become 200.
- When the match came from an alias rather than the label, show the matched alias under the option in small secondary text, so the person trusts the suggestion: **Valima** with *walima* beneath it. The combobox already renders a two-line row shape elsewhere; follow it rather than inventing one.
- Keep the existing free-text fallback row exactly as it is. It is the safety net and it works.
- `sanitizeEventTypeOptions` accepts and preserves `aliases` from `websiteFormOptions`, dropping non-strings. Cap the array at 20 per option.
- `FALLBACK_EVENT_TYPES` carries aliases for the same types as the table above, so the fallback behaves like the live list.

Tests: `walima` surfaces Valima and only Valima; `mehndi` surfaces Mehendi; `godh bharai` surfaces Baby Shower; an alias match renders the hint line and a label match does not; a word matching nothing still produces the free-text row.

## 4. Dropdown Manager edits aliases

Flutter. Wherever event types are edited today, allow aliases to be added and removed — a simple chip input, comma or enter to add. The point is that the next unfamiliar spelling is a ten-second edit in the app rather than a deploy. Validate: trim, lowercase, no duplicates within an item, cap 20. Widget test.

## 5. Separate commit — the test that has been red on `main`

`functions/test/notifications.test.ts`, `system actor sends to all recipients without excluding anyone`, fails `0 !== 3`. It has been failing since `316782e1 fix(notify): skip status_changed pushes for system auto-close`, which deliberately stopped status pushes for `statusUpdatedBy: "system"`. The test still asserts the old behaviour. Update the test to the intended behaviour. Do not change the production code to satisfy the old test — the commit was the fix, the test is the leftover.

---

In the final summary: each change with file and one line, test results for both repos, the dry-run output of the seed script, and whether any alias in the table collided with an existing value or another type's alias.

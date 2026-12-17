# Receipt matching

A receipt can be attached straight to a transaction, or sent to the user's **receipt bin** (an upload, an email, the mobile app). For the bin, HCB works out which of the user's card charges that are missing a receipt it belongs to, and suggests it. This guide covers how that works, and the experiment that runs a model alongside it.

## The flow

1. A receipt is created without a transaction. `Receipt` enqueues `Receipt::SuggestPairingsJob`, except for emailed receipts and quick-expense uploads, which run it inline (`Receipt::SYNCHRONOUS_SUGGESTION_UPLOAD_METHODS`).
2. `ReceiptService::Suggest` first has `ReceiptService::Extract` read the receipt's text into fields (merchant, total, date, card, zip) and a suggested memo.
3. It then scores every candidate with `ReceiptService::Match#distance`, from 0 (every field matches) to 100, and saves a `SuggestedPairing` for each.
4. The receipt bin shows the closest pairing per receipt when its distance is 50 or less (`User::ReceiptBin`). An emailed receipt within 20 of a charge is attached automatically (`Suggest::AUTO_ATTACH_DISTANCE`).
5. The person accepts, ignores, or attaches the receipt somewhere else themselves.

Matching runs on upload and when a receipt is moved back to the bin. The latter reuses any extracted data, preserves reviewed pairings, and never auto-attaches the receipt again.

The Ruby matcher scores all of the user's eligible card charges missing a receipt. Equal scores favor the most recent charge. A candidate whose Stripe merchant data has no name misses the merchant-name check.

## The experiment

`ReceiptService::Match` is a [Squishling](https://github.com/Coolhand-Labs/squishling) class in [apprentice mode](https://github.com/Coolhand-Labs/squishling/blob/main/docs/apprentice.md), so that a model can be measured against the code above without serving anyone:

- The comparison uses the Ruby result actually offered in the receipt bin or used to auto-attach an email receipt.
- A model reads the receipt file and the newest `Match::MAX_CANDIDATES` eligible charges. Its answer is recorded and compared, and never shown to anyone. A Ruby pick older than the model's candidate window can appear in the results.
- It gets the file and the candidates, and nothing the OCR or the extraction produced, so the two paths are independent readings of the same receipt.
- The low-priority `Receipt::ShadowMatchJob` runs after pairing writes and any email auto-attachment; the bin refresh and email reply don't wait for it. It uses the candidates and Ruby result from suggestion time. Deleted receipts are skipped.

The baseline extraction request is pinned in `spec/services/receipt_service/extract_spec.rb`. It also reads fields the matcher doesn't use (such as the invoice number, saved as `extracted_invoice_number`); adding one changes the baseline's prompt. Coolhand picks that up as a new version of the prompt under the same workload and tracks results against it, so compare baseline results within a prompt version.

## What's recorded

Everything is an Ahoy event (the app's generic event log, so no new tables), written by `ReceiptService::MatchLog`:

- **A shadow run** ("Receipt match run"): what each path picked, the offered IDs, whether the Ruby pick was offered, whether the picks agreed when comparable, any error, and the id of the model's request.
- **What people do with a suggestion**: accepted, ignored, reversed, attached by hand, the receipt deleted from the bin, and the suggested memo kept, declined, or edited. Early actions without a previous model answer are recorded immediately and sent when an answer is available. A bin deletion is neutral rather than evidence of a bad match.

After a receipt is moved back to the bin, its match actions and comparisons stay in Ahoy. Coolhand still captures eligible shadow requests, but receives no further human match feedback or Ruby comparisons, and no new model-validation feedback is queued after reversal. Match feedback jobs recheck reversal before delivery; sends already in flight cannot be recalled. This avoids attributing decisions to the previous run until actions and runs share a suggestion-generation ID.

A receipt's events outlive it. Ahoy events have no foreign key to cascade from, and nothing should: a receipt deleted from the bin is itself an event, recorded once the receipt is gone, and the run it answers stays so the deletion can be scored against what the model picked. Deleting the run along with the receipt would drop exactly the receipts nobody wanted from the evaluation.

## Coolhand

[Coolhand](https://coolhandlabs.com) captures only the two receipt workloads below. Other LLM requests, including card-grant pre-authorization requests with signed screenshot URLs, do not opt in.

- **To look at results:** the workloads are `ReceiptService::Match#call` (the model) and `ReceiptService::Extract.features` (the baseline's reading).
- **Feedback on the model's request:** Squishling compares the Ruby result (creator `squishling`), and `ReceiptService::MatchFeedback` sends what people did (creator `hcb-user:…`) via `Receipt::SendMatchFeedbackJob`. Neither sends corrections naming a charge the model was not offered. A lost send costs a data point and nothing else.
- **Feedback on the suggested memo** goes to the extraction request. The transaction memo editor skips feedback when multiple receipts are attached; the rename still saves. Accept and Accept-with-memo identify the receipt directly.

Requests are matched to feedback by `client_unique_id`, and neither id holds personal data:

- The model's request: `receipt-match:<receipt id>:<uuid>.<n>`. Squishling numbers a call's requests from 1, so feedback uses the request id recorded on the run event, not a guess.
- The extraction request: `receipt-extract:<receipt id>`. Retries can repeat this ID.

## Deploying

The Flipper flag `receipt_matching_shadow` is off by default. Enable it only for a reviewed cohort after confirming that the receipt file may be sent to OpenAI. The shadow job allows up to 50 attempts per user per hour and skips when the cache counter is unavailable. Disabling the flag also stops queued jobs that have not begun.

With the flag off, baseline extraction still sends OCR text to OpenAI as before, but no receipt request or feedback goes to Coolhand, even if `COOLHAND__API_KEY` is configured. For flagged receipt owners with the key configured, Coolhand can store the baseline's OCR text, shadow receipt files and candidate data, and user-written memo feedback. Confirm the retention and deletion terms for all of these before enabling a cohort. Without the key, the flag can still enable the OpenAI shadow call and the run is logged in Ahoy.

## Testing

`spec/support/squishling_support.rb` forbids real provider calls in every spec and runs shadow runs inline. Script a model's answer with `fake_squishling` (see `spec/services/receipt_service/match_spec.rb`). `spec/services/receipt_service/coolhand_integration_spec.rb` runs the real Squishling adapter and Coolhand client with only the HTTP endpoints stubbed. Coolhand is off in the test environment unless a spec turns it on.

# Receipt matching

A receipt can be attached straight to a transaction, or sent to the user's **receipt bin** (an upload, an email, the mobile app). For the bin, HCB works out which of the user's card charges that are missing a receipt it belongs to, and suggests it. This guide covers how that works, and the experiment that runs a model alongside it.

## The flow

1. A receipt is created without a transaction. `Receipt` enqueues `Receipt::SuggestPairingsJob`, except for emailed receipts and quick-expense uploads, which run it inline (`Receipt::SYNCHRONOUS_SUGGESTION_UPLOAD_METHODS`).
2. `ReceiptService::Suggest` first has `ReceiptService::Extract` read the receipt's text into fields (merchant, total, date, card, zip) and a suggested memo.
3. It then scores every candidate with `ReceiptService::Match#distance`, from 0 (every field matches) to 100, and saves a `SuggestedPairing` for each.
4. The receipt bin shows the closest pairing per receipt when its distance is 50 or less (`User::ReceiptBin`). An emailed receipt within 20 of a charge is attached automatically (`Suggest::AUTO_ATTACH_DISTANCE`).
5. The person accepts, ignores, or attaches the receipt somewhere else themselves.

Receipts already on a transaction aren't matched, and matching runs only when a receipt is created. So a receipt attached at upload and later sent to the bin (`ReceiptsController#reverse`) gets no suggestions. Before this, every receipt was matched at upload, so a reversed one showed the pairings written back then, stale by the time anyone saw them.

The candidates are `user.card_charges_missing_receipt` (ledger items), newest first, capped at `Match::MAX_CANDIDATES`. A candidate whose Stripe merchant data has no name just misses the merchant-name check. The old matcher raised on one, which failed the whole run and left the receipt without suggestions.

## The experiment

`ReceiptService::Match` is a [Squishling](https://github.com/Coolhand-Labs/squishling) class in [apprentice mode](https://github.com/Coolhand-Labs/squishling/blob/main/docs/apprentice.md), so that a model can be measured against the code above without serving anyone:

- Its Ruby code (the scoring) answers every call, as it always has.
- Alongside it, a model reads the receipt's file and the same candidates, and picks a charge too. Its answer is recorded and compared, and never shown to anyone. It runs only for receipts still in the bin (`shadow?`).
- It gets the file and the candidates, and nothing the OCR or the extraction produced, so the two paths are independent readings of the same receipt.
- It runs inside the call, in the Sidekiq job that suggests (`Receipt::SuggestPairingsJob`, or the routing job behind `ReceiptBinMailbox`), so no web request waits on a model and the run is recorded before anything is judged against it (`config/initializers/squishling.rb`).

**Don't change the baseline.** `Extract.features`, the LLM call `Extract` makes, keeps the model, prompt, truncation and parsing it has always had, because the model is measured against it. Only its transport changed (RubyLLM, pinned to the same chat-completions request). A spec pins the request.

## What's recorded

Everything is an Ahoy event (the app's generic event log, so no new tables), written by `ReceiptService::MatchLog`:

- **A shadow run** ("Receipt match run"): what each path picked, whether they agreed, any error, and the id of the model's request.
- **What people do with a suggestion**: accepted, ignored, reversed, attached by hand, the receipt deleted from the bin, and the suggested memo kept or edited.

A receipt's events outlive it. Ahoy events have no foreign key to cascade from, and nothing should: a receipt deleted from the bin is itself an event, recorded once the receipt is gone, and the run it answers stays so the deletion can be scored against what the model picked. Deleting the run along with the receipt would drop exactly the receipts nobody wanted from the evaluation.

## Coolhand

[Coolhand](https://coolhandlabs.com) monitors all of the app's LLM calls (`config/initializers/coolhand.rb`), not only these. Squishling files each squished call under its own workload on its own once Coolhand is configured.

- **To look at results:** the workloads are `ReceiptService::Match#call` (the model) and `ReceiptService::Extract.features` (the baseline's reading).
- **Feedback on the model's request:** Squishling sends the Ruby result as feedback (creator `squishling`), and `ReceiptService::MatchFeedback` sends what people did (creator `hcb-user:…`) via `Receipt::SendMatchFeedbackJob`. A lost send costs a data point and nothing else.
- **Feedback on the suggested memo** goes to the extraction request.

Requests are matched to feedback by `client_unique_id`, and neither id holds personal data:

- The model's request: `receipt-match:<receipt id>:<uuid>.<n>`. Squishling numbers a call's requests from 1, so feedback uses the request id recorded on the run event, not a guess.
- The extraction request: `receipt-extract:<receipt id>`.

## Deploying

There's no feature flag: the shadow run happens for every receipt that goes to the bin. It sends the receipt's file to the model provider, and Coolhand stores the requests it captures, so receipt contents leave the app. Confirm Coolhand's retention and deletion terms before deploying with a `COOLHAND__API_KEY`. Without the key Coolhand doesn't start: the shadow run still happens and its Ahoy event is still written, but no request is captured, so there's nothing to look at or send feedback on there.

## Testing

`spec/support/squishling_support.rb` forbids real provider calls in every spec and runs shadow runs inline. Script a model's answer with `fake_squishling` (see `spec/services/receipt_service/match_spec.rb`). `spec/services/receipt_service/coolhand_integration_spec.rb` runs the real Squishling adapter and Coolhand client with only the HTTP endpoints stubbed. Coolhand is off in the test environment unless a spec turns it on.

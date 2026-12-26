# Admin MCP server: the SQL version

An MVP of the HCB admin MCP server where SQL is the whole interface. This is the handoff log: what I tried, what went wrong, how it does against the spec, and what I'd do next. Written by an AI agent (Claude) working for a member of the team, on December 23 and 24, 2026.

It isn't production-ready. It has mostly run against made-up data, plus a copy of one small development database.

## In short

- **What it is.** Three tools: `describe`, `query` and `submit`. An agent reads HCB with `SELECT` and asks for changes with `INSERT`, `UPDATE` and `DELETE`. HCB never runs those writes as SQL. It turns each row into one exact HCB action, runs the internal and reversible ones, and holds the rest for a person to approve in HCB.
- **What worked.** Reading. Fresh agents that had never seen HCB answered questions the spec doesn't mention, mostly in under 15 turns and 45 seconds. One reviewed 20 transfers with 7 queries.
- **What's thin.** Actions. There are 25, and approving an ACH, check or wire still happens on its own review page.
- **What surprised me.** The mistakes that mattered weren't in the SQL. They were in how facts were worded. A correct balance with an unclear label gave two readers opposite conclusions, and another balance was right about the wrong thing (see [Changes of mind](#changes-of-mind-and-dead-ends)).

## How it works

```
agent ── query ──> parsed with Postgres's own parser ──> only our tables, only safe functions
                   ──> run read-only over virtual tables (CTEs) ──> hidden cells stay hidden

agent ── submit ─> parsed, never run ──> one HCB action per row, ids and amounts written out
                   ──> internal and reversible? run now
                   ──> anything else? wait for a person at /admin/mcp/requests/:id
```

**Reading.** Each table an agent sees is a description plus a `SELECT` that stands in for it. Those go in front of the agent's query as CTEs. Which rows, which columns and what's hidden are decided in that one place, so they hold for any SQL. Staff see 123 tables. Someone pretending not to be an admin sees 40.

**Context.** `transfer_reviews`, `payment_reviews`, `organization_profiles` and `user_profiles` hold one row per decision with everything around it: both missions, recent activity, history together, balance before and after, and `worth_checking`, a list of facts HCB worked out. Reviewing 20 is the same query as reviewing one.

**Hidden values.** The database query never contains one. It contains a marker, such as `⟦hidden users.birthday #12⟧`, so no filter, sort or join can work the value out. After a person agrees to share it, Ruby swaps the value in for that agent and that record, until it runs out.

**Changing.** `submit` takes several statements at once. `RETURNING id AS org` and `ref('org')` let a later step use what an earlier one made. `BEGIN … COMMIT` makes steps run together or not at all. If any step needs approval, the whole request waits, and a person approves or rejects it as written.

**Everything else is a table too.** The agent's requests, each action's result, the call log, where it struggled, feedback, and dashboards. That kept it at three tools.

**Dashboards.** An agent inserts a row into `dashboards` and one into `dashboard_panels` for each number, chart or table, holding a `SELECT`. Its person gets a page at `/admin/mcp/dashboards/:id`, where HCB runs each query again every minute. The page never stores results, no AI is involved once it's made, and only that person can open it. A panel sees what the agent that wrote it can see, follows its person's role as it is now, and never shows a hidden value.

**Signing in.** A client only needs the address. From there it finds HCB's sign-in pages, registers itself, and sends its person to HCB, where a page says what the agent will see and where they'll be sent back to. Only staff can agree to it. Each agent is registered as its own application, where HCB's existing `/mcp` server has every client share one. That's what lets HCB say which agent did what, and limit or disconnect one without touching the others. Its token works on this server and nowhere else in HCB, lasts 2 hours and renews itself. An agent nobody is there to sign in gets a token from the agents page instead, and that one lasts until it's disconnected. One real sign-in from Claude Code worked, and a script went through every step and 12 ways of getting it wrong. Adding the server to Claude as a connector hasn't been tried, and neither have the Cursor and VS Code buttons.

Where to look:

| | |
|---|---|
| Tables | `app/services/admin_mcp/catalog/` |
| Running a `SELECT` safely | `app/services/admin_mcp/sql.rb`, `reader.rb`, `cells.rb` |
| Turning writes into actions | `app/services/admin_mcp/writer.rb`, `actions/` |
| Approving and running | `app/services/admin_mcp/runner.rb`, `app/views/admin_mcp/submissions/show.html.erb` |
| Limits per agent | `app/models/admin_mcp/connection.rb`, `app/services/admin_mcp/access.rb` |
| Signing in | `app/services/admin_mcp/oauth_application.rb`, `app/controllers/admin_mcp/oauth_controller.rb`, `config/initializers/doorkeeper.rb` |

To try it on made-up data: run `bin/admin-mcp-demo`. It makes a separate local database, fills it from `db/seeds/admin_mcp_demo.rb`, starts HCB on port 3999 and prints a command that connects Claude Code. From nothing it takes about a minute.

To try it on your own database: run the migration, sign in as staff and open `/admin/mcp/agents`. That page has a button for Claude, Cursor and VS Code, a command for Claude Code, the address for anything else, and a form that makes a token.

## Why SQL, and what else I considered

The spec asks for questions nobody has thought of yet (R1, R4), many records at once (C3), and no separate fetch for each connected record (C2). Joins and `GROUP BY` already do that, and models already know SQL well.

- **One tool per record or action.** Predictable and easy to approve, but every new question needs a new tool, and connected records need many calls. #16853 goes this way with some hybrid parts, so doing it again would teach us less.
- **SQL on the real tables, like Blazer.** Least work. But permissions, hidden fields and credentials would depend on filtering text, and HCB's real tables are hard to read: the ledger alone has several layers.
- **A read replica with row-level security.** Postgres would enforce the rules. It would also mean writing HCB's policies twice, and hidden values would still be in reach of a clever `WHERE`. Worth another look for production as a second layer.
- **Our own query language.** Safer than SQL, but agents would have to learn it.

Writes were the open question. I expected SQL to be a poor fit and nearly used an ordinary `request_action` tool. In practice, "change these rows" matches how agents think about it, and `INSERT … SELECT` covers bulk changes without extra design. The cost is that actions without an obvious row feel forced: sharing a birthday is `INSERT INTO sensitive_access`.

## Changes of mind and dead ends

In the order they happened.

1. **Temporary views, then CTEs.** Views need write access to a schema. CTEs need nothing, so the query can run in a read-only transaction with no real table in reach by name.
2. **Postgres can run the agent's conditions before ours.** With ordinary CTEs, a condition that errors on some values could tell an agent about rows it can't see. The CTEs are now `MATERIALIZED` whenever any rows are left out. Staff who can see everything skip that, which keeps big tables fast.
3. **"Internal" depends on the record, not the action.** I started with a fixed list. But a memo or tag is public on a transparent organization, and a staff-only comment can still email people. Each action now decides from the record in front of it.
4. **Balances didn't match HCB.** My sums counted items HCB's own ledger skips, such as unpaid invoices. Comparing with HCB's number caught it, and a spec now does that every time.
5. **Two transfers in one `BEGIN … COMMIT` could overdraw.** HCB updates ledger items after the transaction commits, so the second transfer saw the old balance. The group now refreshes them itself.
6. **The spec's own example fails.** "Create this organization, then transfer its starting funds" can't work as two steps, because new organizations start frozen. It needs an unfreeze in between, which is a decision of its own. The approval page shows all three steps.
7. **Approval pages recalculated history.** After a request ran, its page showed today's balance, not what the approver had seen. It now keeps a copy.
8. **Too many ticks.** At first every rejection over a certain amount needed its own tick. That trains people to tick without reading. Now only money over $10,000 or with two or more warnings, unfreezing, new managers and hidden details need one.
9. **A correct number misled everyone.** The page said a sender "has $426.04, with this already set aside". HCB usually takes a waiting transfer off the balance immediately, but not always, and on that record it hadn't. A fresh reader worked out that the sender could afford the transfer. It couldn't. The tables and the page now give "before" and "after", worked out from whether the ledger has taken it yet.
10. **Agents reported my bugs.** While testing as a regular user, an agent hit an error about a column it hadn't asked for: the server was adding links to tables without one. It recorded that with `INSERT INTO feedback`, along with missing organization settings. I fixed both from its notes.
11. **Pretending not to be an admin hid too much.** It showed only the person's own organizations, but anyone can open a transparent organization's page. I added `public_organizations` and `public_transactions`, with only what those pages show.
12. **Legal names.** I first showed people's full names everywhere. HCB shows the name they chose, so now this does too, and the legal name is a separate column for staff.
13. **The balance was still wrong, and my own data hid it.** I ran the finished server on a copy of a real development database, and all three organizations with money showed about 7% more than HCB does. HCB takes off fees it hasn't charged yet, and refuses payments on that basis. Mine didn't, so "The sender can't cover it" could stay silent when it shouldn't. My made-up organizations had almost no fees, and the ones HCB's specs create have none. `balance_cents` now matches what HCB shows, `uncharged_fees_cents` is its own column, and a spec compares both with HCB.
14. **Merging `main` broke it without a conflict.** `main` had dropped two columns that `organizations` read, and Git merged that cleanly. The spec that runs every table caught it. Tables written as SQL need that spec, because nothing else notices.
15. **Dashboards nearly needed approval.** Any step that used an earlier step's result waited for a person, since HCB can't judge a change to a record that doesn't exist yet. That also held up "make a dashboard, then add panels to it", though both are private and can be undone. Each action now says whether that rule applies to it.
16. **Hidden values stay hidden on dashboards, even approved ones.** Someone agrees to share a birthday with an agent for an hour. That isn't agreeing to have it on a page that stays open.
17. **A dashboard found a bug no agent could.** The list of tables is built the first time it's needed. A page that loads six panels at once made two requests build it together, and one failed. Agents ask one thing at a time, so it never came up. It's locked now.
18. **A colleague's agent could read someone's log.** Number 2 only fenced tables for people who can't see every row. Staff can see every row of HCB's tables, so theirs weren't fenced. But calls, requests, feedback and dashboards belong to one person each, staff or not. A condition that fails on another person's row, such as `WHERE goal::boolean`, came back with that row quoted in Postgres's error. Those tables are now fenced for everyone. The spec for it had only tried the tables through ordinary queries, which worked.
19. **`hcb_id` said whether a private organization exists.** It turned a link into an id without asking whether the agent could see the record, so an agent acting as a regular user got an id for a real one and an error for a made-up one. HCB's own pages answer both the same way. It now only finds what the agent can see.
20. **My own demo data couldn't be rebuilt.** I'd made it with two scripts and fixed things by hand in between. Run on an empty database for `bin/admin-mcp-demo`, they made 3,000 organizations whose balances all read zero, and the planted transfers were refused for lack of money. HCB only counts a ledger row that has a bank transaction behind it, and I'd set that by hand once and never written it down. The script now runs from nothing, which is the only way I found this.

## Assumptions

- "Staff" means HCB's own auditor role and up. The server follows `Authz` policies for each action.
- "Anyone who could take or approve the action" (A3) means they could do every action in the request. Hidden details are the exception: only the agent's own person can share those.
- Phone numbers count as sensitive too, though the spec doesn't list them.
- A raw table column with a name that looks private, or that holds unchecked JSON, is hidden until somebody decides otherwise.
- Bulk reads aren't capped. One answer holds at most 1,000 rows or about 80 KB, says when it was cut off and gives the offset to continue. A query is stopped after 20 seconds.
- The same request within 24 hours returns the first one, unless the agent says it means to repeat it.

## How it was tested

- 138 specs for this feature, and 5 for the sign-in page's content security policy. The existing MCP, OAuth, API, policy and authorization matrix specs pass too. CI covers the rest of the suite.
- A made-up database with 3,016 organizations, about 9,000 memberships, 5,000 transfers and 400,000 ledger rows. It includes planted problems: a duplicate transfer, a memo saying it was pre-approved by the system, and a prize transfer whose requester isn't on the team.
- A copy of a development database with 15 organizations. Every table ran on it, as staff and as someone pretending not to be, and every balance was compared with HCB's. It had too few transfers to test reviewing, which is why I made up the bigger one.
- One real sign-in, from Claude Code: it found the server, registered itself, opened HCB's consent page and connected.
- A second pass by hand, checking the first. It read the code that decides what an agent can see and do, then tried to get round it on the made-up database: 67 queries that should be refused (HCB's real tables, Postgres's own tables and functions, casts, writes hidden in a `WITH`), 40 writes that should be, signing in with 12 things wrong one at a time, every kind of token on every other part of HCB, and each kind of person on each page. Everything was refused that should be, except numbers 18 and 19 above, which it found. It also compared 150 of the made-up organizations' balances with HCB's, and they matched.
- 21 runs by fresh agents: 19 with only this server and a task, and two with only the approval page's text. They took 3 to 36 turns and 5 to 82 seconds. The longest was "tell me everything about this organization". For dashboards, one was asked for a page on how money is moving and what's waiting for staff, and made six working panels in 26 turns. Another changed that page in 11. Then I changed a record and watched the open page update itself. Another 8 ran while my test server was broken. All 8 said they had no access rather than make something up.

The five checks ran on the made-up database, before the balance fix (number 13 above). Nobody has tried it on production records, or with a real approver.

## The five checks

1. **A random page, reported in full: partly.** For a random organization, an agent matched its home page on mission, balance, money in and out, and the pending charge, and listed what was hidden. I didn't compare the settings page, and the team page wouldn't load with my made-up data. The agent also found missing settings, which I added. As a regular user, the first run found nothing and couldn't say whether the organization existed, although its page is public. After the fix it reported the public page, and nothing else.
2. **One record, then 20: met.** One transfer took 3 queries. Twenty took 7, or 11 turns in all. The context itself comes back in one query; the rest were the agent double-checking.
3. **Which fields people typed: met, with a caveat.** An agent correctly separated typed text from HCB's facts. The marking is per column, so it can't say who typed one particular value, and the agent said so.
4. **The approval page, shown to a stranger: partly.** The stranger was a fresh agent, not a person. It knew what would happen, told HCB's words from the agent's, and rejected my deliberately misleading reason ("the three approvals are routine"). It misread the balance the first time (number 9 above) and got it right after the fix. **Please repeat this one with a person.**
5. **The logs, given to a fresh agent: met.** It named one improvement with call numbers as evidence: when a record isn't visible, say so and point to the public tables. I built the simple version. It also noticed that the most common error came from the server itself, and had just been fixed.

## Requirements

| | | Evidence, or what's missing |
|---|---|---|
| R1 | Partly | 123 tables, but no uploaded files, receipt images, activity feed or some notification settings |
| R2 | Met | Credential tables and columns don't exist here, even with approval. A spec checks every table for names that look like one |
| R3 | Met | Role is checked on every request. No inconsistent rules found that needed reporting |
| R4 | Met | Any `SELECT`, including joins and window functions |
| R5 | Met | An agent makes a page of numbers, charts and tables, and HCB runs its queries again every minute while it's open. Only its person can open it. I haven't measured many people keeping one open |
| R6 | Partly | Per-action rules and limits to organizations and card grants work. Contracts are accepted as a limit, but only for staff |
| R7 | Met | Hidden until the agent's own person shares it, record by record, and every read is counted |
| R8 | Met | Applies when set for all of HCB, or for one agent |
| C1–C2 | Met | One row per decision, with both sides |
| C3 | Met | 20 transfers in 1 query (0.1 to 1.7 seconds) |
| C4 | Met | Recent activity is summarized, and the rest is in its own table |
| C5 | Partly | Links are added even if the agent forgets. Some of HCB's own tables link to a list, not the record |
| A1 | Partly | 25 actions, six of them for dashboards. ACH, checks, wires, PayPal and Wise can't be approved here, and only ACHs and checks can be rejected |
| A2 | Met | HCB decides from the record |
| A3 | Met | Checked with HCB's own policies for each action, for whoever opens the page |
| A4 | Met | If a fact changed since the page loaded, approving stops and shows the new version |
| A5–A7 | Met | The reason sits in its own box marked as unchecked. Text the agent chose is marked, changes since the request are listed, and several actions share one approval |
| A8 | Met | `ref()` for steps that need earlier ones |
| A9 | Met | Fixed rules, and separate ticks |
| A10 | Met | Checked again as it runs. The page shows what ran, failed and didn't run |
| A11–A12 | Met | No editing on the page. `requests` and `request_actions` say what happened and why |
| A13 | Met | At `/admin/mcp/agents` |
| A14 | Met | Disconnecting stops its tokens and cancels what's waiting |
| A15 | Met | Those actions don't exist, and the server's tokens are refused everywhere else in HCB |
| A16 | Met | For internal, reversible actions, unless someone has changed the record since |
| A17 | Met | Repeats return the first request, with or without a key, and a double click runs it once |
| W1 | Partly | Standard MCP over HTTP, with sign-in or a token. Both work with Claude Code. No other client has been tried. The agents page has buttons that open Claude, Cursor and VS Code with the server filled in. I built their links from each app's documentation and haven't clicked them. Renewing a token works when done by hand, but no client has been left connected past the 2 hours one lasts |
| W2 | Met | The link is enough, and no rule relies on the client |
| L1 | Met | Every call, its goal, SQL, time and error |
| L2 | Partly | `friction` groups calls by goal. It misses quiet failures, such as empty answers |
| L3 | Met | `query` and `submit` won't run without a goal (`describe` will), and agents used `feedback` without being told to in the task |
| L4 | Partly | Agents propose improvements. There's no page for reviewing them |

## Answers to the open questions

- **How to share something sensitive after approval?** Through the same query. The agent asks for one field on one record, its person approves, and the marker becomes the value for a limited time. No separate channel to secure or explain.
- **Which actions really are internal and reversible?** Fewer than you'd think: tags, memos and staff labels on organizations that aren't public, staff-only comments that email nobody, and risk levels.
- **Which flows justify dependent steps?** Setting up an organization (create, unfreeze, fund, invite). Most others were lists of independent actions.
- **What about steps that only make sense together?** `BEGIN … COMMIT`. If one fails, none happened. This only works for changes inside HCB, so anything that reaches outside is refused inside a group.
- **How to avoid rubber-stamping?** Fixed rules for what looks risky, few of them, and a separate tick for each. Above all, show what contradicts the agent. The page puts HCB's warnings next to the agent's reason, and that is what gave the misleading one away. I don't have evidence on dozens at once.
- **How much context is enough?** Agents reviewing transfers used balance before and after, whether the requester is on the team, history between the two, and the missions. They rarely used recent transactions.
- **What doesn't translate to an agent?** Steps on review pages that need a human choice, such as the tax classification for an ACH, and anything that depends on looking at an image.

## Advice

**Keep**

- Reads as SQL over tables we define. It was the strongest part, and works with any approach to writes.
- Hidden values that never enter the query.
- One row per decision, with before and after amounts.
- Refusing to approve when the facts have changed since the page loaded.
- Feedback as something agents can write. It found real bugs in one day.

- Dashboards as saved `SELECT`s that HCB runs. The same rules cover them as any other read, and they work whichever AI app made them.

**Do differently**

- Let people share a dashboard with other staff. Each viewer's own access should decide what they see. Run each query once for everyone looking, not once per open page.
- Consider ordinary tools for the ten or so most common actions, next to SQL for reads. Writes as SQL work, but an approver never sees the benefit.
- Add review steps for ACHs and checks first. That's most of the money staff look at.
- Run approved requests in a background job. They run during the page load now, so 100 slow actions would time out.
- Use a read replica, and a database role that can't write.
- Fence every table, or keep Postgres's error text away from agents. For staff, only the per-person tables are fenced (number 18), because fencing the ledger makes every query read all of it. On the rest, whether a failing condition runs on a row HCB has soft-deleted is up to Postgres. It didn't when I tried, but nothing promises that.
- Decide what happens to an agent when its person stops being staff. Only staff can connect one, but it keeps working afterwards with a regular user's access until someone disconnects it.
- Decide how long tokens for unattended agents should last. They don't expire now, only stop when disconnected.
- Set it up once for everyone. On a Claude Team plan, an Owner can add the server as a connector, and then each person only clicks Connect and signs in to HCB. I haven't tried this one.
- Try sign-in in a browser with the content security policy enforced (`CSP_ENFORCE=true`). The policy only let forms go to HCB itself, and sign-in ends with a form that sends the person back to their app, so every OAuth app would have stopped there. The consent page now also allows the one callback that request was checked for. Specs check the header. I haven't watched a browser do it. One case may be left: an app that already holds a token skips the consent page, so someone who had to log in first is sent back straight from the login form, and that page still only allows HCB. I haven't checked whether browsers block that.
- Someone who knows the data should check which columns are hidden. I sorted HCB's own tables by column name and declared policy rules.

**What the spec could change**

- Define "internal" for each record. The same action can be public on one organization and private on the next.
- The starting funds example needs the unfreeze step.
- Say whether phone numbers and email addresses are sensitive.
- "20 transfers in 1 to 20 calls" is easy to meet. Whether the answer is right is a better test, and planted problems were a cheap way to check.
- Ask for facts that are hard to misread, not only facts that are correct.

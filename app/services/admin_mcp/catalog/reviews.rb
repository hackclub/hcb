# frozen_string_literal: true

module AdminMcp
  class Catalog
    # A decision's context in one row (C1-C4): what's being decided, both sides of
    # it, their history, and facts worth a second look. Reviewing 20 is one query.
    #
    # They're written in terms of the other virtual tables, so they can only show
    # what those would. Someone who can't see an organization gets a note saying
    # it's hidden rather than a blank.
    module Reviews
      NOT_VISIBLE = "'[hidden: this agent can''t see that organization]'"
      # Rows that moved, or are moving, money.
      MOVED = "'intended', 'reversed', 'released', 'rejected', 'failed', 'canceled', 'declined'"

      module_function

      def add_to(all)
        @all = all
        outgoing_payments
        transfer_reviews
        payment_reviews
        organization_profiles
        user_profiles
        review_queue
        all
      end

      def table(name, about, group: "Start here")
        table = Table.new(name, about, group:)
        yield table
        @all[table.name] = table
      end

      def recent(organization_id, limit = 5)
        <<~SQL.squish
          (SELECT jsonb_agg(jsonb_build_object('date', x.date::date, 'amount_cents', x.amount_cents, 'memo', x.memo, 'type', x.type, 'status', x.status, 'url', x.url))
           FROM (SELECT date, amount_cents, memo, type, status, url FROM transactions WHERE organization_id = #{organization_id} ORDER BY date DESC LIMIT #{limit}) x)
        SQL
      end

      def moved(organization_id, sign, days)
        "COALESCE((SELECT sum(x.amount_cents) FROM transactions x WHERE x.organization_id = #{organization_id} AND x.amount_cents #{sign} 0 AND x.date > now() - interval '#{days} days' AND x.status NOT IN (#{MOVED})), 0)::bigint"
      end

      def flags(pairs)
        "array_remove(ARRAY[#{pairs.map { |text, condition| "CASE WHEN #{condition} THEN '#{text.gsub("'", "''")}' END" }.join(", ")}], NULL)"
      end

      # What an organization had before a waiting payment, and would have after.
      # HCB usually takes a payment off the balance as soon as it's asked for, so
      # the balance alone doesn't say whether they can afford it.
      def before_and_after(table, id, organization, amount, waiting)
        <<~SQL.squish
          LEFT JOIN LATERAL (
            SELECT #{organization}.balance_cents - COALESCE(taken.cents, 0) AS before_cents, #{organization}.balance_cents - COALESCE(taken.cents, 0) + COALESCE(taken.cents, -(#{amount})) AS after_cents
            FROM (SELECT sum(x.amount_cents)::bigint AS cents FROM transactions x WHERE x.source_table = #{table} AND x.source_id = #{id} AND x.organization_id = #{organization}.id AND x.amount_cents < 0) taken
            WHERE #{waiting}
          ) money ON true
        SQL
      end

      # Both sides of a transfer look the same.
      def organization_columns(t, side, ref)
        t.column :"#{side}_organization_id", "t.#{side}_organization_id"
        t.user_written :"#{side}_organization", "t.#{side}_organization"
        t.column :"#{side}_url", "#{ref}.url"
        t.user_written :"#{side}_mission", "CASE WHEN #{ref}.id IS NULL THEN #{NOT_VISIBLE} ELSE #{ref}.mission END"
        t.column :"#{side}_plan", "#{ref}.plan"
        t.column :"#{side}_balance_cents", "#{ref}.balance_cents", ("Right now. A waiting transfer is usually taken off already, so judge one by the before and after columns" if side == :from)
        t.column :"#{side}_created_at", "#{ref}.created_at"
        t.column :"#{side}_is_transparent", "#{ref}.is_transparent"
        t.staff :"#{side}_risk_level", "#{ref}.risk_level"
        t.staff :"#{side}_labels", "#{ref}.labels"
        t.column :"#{side}_money_in_90_days_cents", moved("#{ref}.id", ">", 90)
        t.column :"#{side}_money_out_90_days_cents", moved("#{ref}.id", "<", 90)
        t.user_written :"#{side}_recent_transactions", recent("#{ref}.id")
      end

      def transfer_reviews
        table(:transfer_reviews, "One row per transfer with everything needed to judge it: both organizations' missions, money and recent activity, their history together, who asked, and `worth_checking`.") do |t|
          t.built_from :transfers, :organizations, :transactions, :memberships
          t.from "transfers t LEFT JOIN organizations f ON f.id = t.from_organization_id LEFT JOIN organizations o ON o.id = t.to_organization_id #{before_and_after("'transfers'", "t.id", "f", "t.amount_cents", "t.state = 'reviewing'")}"
          t.column :id, "t.id"
          t.column :url, "t.url"
          t.staff :review_url, "t.review_url"
          t.column :state, "t.state"
          t.column :amount_cents, "t.amount_cents"
          t.user_written :memo, "t.memo"
          t.column :type, "t.type"
          t.column :created_at, "t.created_at"
          t.column :days_waiting, "CASE WHEN t.state = 'reviewing' THEN floor(date_part('epoch', now() - t.created_at) / 86400)::int END"
          t.column :requested_by_id, "t.requested_by_id"
          t.user_written :requested_by, "t.requested_by"
          t.column :requester_role, "(SELECT m.role FROM memberships m WHERE m.user_id = t.requested_by_id AND m.organization_id = t.from_organization_id LIMIT 1)", "On the sending team. NULL: not on it (they may be staff, or on a parent organization)"
          t.column :from_balance_before_cents, "money.before_cents", "What the sender had before this. Only while it's waiting"
          t.column :from_balance_after_cents, "money.after_cents", "What the sender has left if it's approved. Only while it's waiting"
          t.column :worth_checking, flags(
            "First transfer between these two organizations"       => "NOT EXISTS (SELECT 1 FROM transfers p WHERE p.id <> t.id AND p.state NOT IN ('rejected', 'errored') AND p.from_organization_id = t.from_organization_id AND p.to_organization_id = t.to_organization_id AND p.created_at < t.created_at)",
            "Same amount between them within a week: a duplicate?" => "EXISTS (SELECT 1 FROM transfers p WHERE p.id <> t.id AND p.state NOT IN ('rejected', 'errored') AND p.from_organization_id = t.from_organization_id AND p.to_organization_id = t.to_organization_id AND p.amount_cents = t.amount_cents AND p.created_at BETWEEN t.created_at - interval '7 days' AND t.created_at + interval '7 days')",
            "The sender was below zero before this"                => "money.before_cents < 0",
            "The sender can't cover it"                            => "money.before_cents >= 0 AND money.after_cents < 0",
            "More than half of what the sender had"                => "money.after_cents >= 0 AND t.amount_cents * 2 > money.before_cents",
            "The requester isn't on the sending team"              => "t.requested_by_id IS NOT NULL AND f.id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM memberships m WHERE m.user_id = t.requested_by_id AND m.organization_id = t.from_organization_id)",
            "The sender is frozen"                                 => "f.is_frozen",
            "The receiver is frozen"                               => "o.is_frozen",
            "The receiver joined HCB under 30 days before"         => "o.created_at > t.created_at - interval '30 days'",
            "The receiver has no mission written"                  => "o.id IS NOT NULL AND COALESCE(o.mission, '') = ''"
          ), "Facts HCB checked, not a verdict. Based on what this agent can see"
          t.column :earlier_transfers, "(SELECT count(*) FROM transfers p WHERE p.id <> t.id AND p.state NOT IN ('rejected', 'errored') AND p.from_organization_id = t.from_organization_id AND p.to_organization_id = t.to_organization_id AND p.created_at < t.created_at)", "Same direction, before this one"
          t.column :earlier_transfers_cents, "COALESCE((SELECT sum(p.amount_cents) FROM transfers p WHERE p.id <> t.id AND p.state NOT IN ('rejected', 'errored') AND p.from_organization_id = t.from_organization_id AND p.to_organization_id = t.to_organization_id AND p.created_at < t.created_at), 0)::bigint"
          t.column :transfers_back, "(SELECT count(*) FROM transfers p WHERE p.state NOT IN ('rejected', 'errored') AND p.from_organization_id = t.to_organization_id AND p.to_organization_id = t.from_organization_id)", "The other direction"
          organization_columns(t, :from, "f")
          organization_columns(t, :to, "o")
          t.example "SELECT id, amount_cents, memo, from_organization, to_organization, days_waiting, worth_checking FROM transfer_reviews WHERE state = 'reviewing' ORDER BY created_at"
          t.example "SELECT * FROM transfer_reviews WHERE id = 123"
        end
      end

      def outgoing_payments
        table(:outgoing_payments, "ACH, checks, wires, PayPal and Wise in one list. `method` is the table with the rest, and `payment_id` is the id in it.", group: "Money out") do |t|
          methods = { "ach_transfers" => "amount_cents", "checks" => "amount_cents", "wires" => "CASE WHEN currency = 'USD' THEN amount_cents END", "paypal_transfers" => "amount_cents", "wise_transfers" => "usd_amount_cents" }
          t.built_from(*methods.keys)
          t.from "(#{methods.map { |name, usd| "SELECT '#{name}' AS method, id, url, organization_id, organization_name, state, amount_cents, #{name.in?(%w[wires wise_transfers]) ? "currency" : "'USD' AS currency"}, #{usd} AS usd_amount_cents, recipient_name, recipient_email, purpose, created_by_id, created_by, created_at, approved_at FROM #{name}" }.join(" UNION ALL ")}) p"
          t.column :method, "p.method"
          t.column :payment_id, "p.id"
          t.column :url, "p.url"
          t.column :organization_id, "p.organization_id"
          t.user_written :organization_name, "p.organization_name"
          t.column :state, "p.state"
          t.column :amount_cents, "p.amount_cents", "In `currency`"
          t.column :currency, "p.currency"
          t.column :usd_amount_cents, "p.usd_amount_cents", "NULL for wires in another currency"
          t.user_written :recipient_name, "p.recipient_name"
          t.column :recipient_email, "p.recipient_email"
          t.user_written :purpose, "p.purpose"
          t.column :created_by_id, "p.created_by_id"
          t.user_written :created_by, "p.created_by"
          t.column :created_at, "p.created_at"
          t.column :approved_at, "p.approved_at"
        end
      end

      def payment_reviews
        table(:payment_reviews, "One row per outgoing payment with everything needed to judge it: the organization, whether it has paid this recipient before, and `worth_checking`.") do |t|
          same_recipient = "p.payment_id <> q.payment_id AND q.organization_id = p.organization_id AND q.state NOT IN ('rejected', 'failed') AND ((q.recipient_email <> '' AND lower(q.recipient_email) = lower(p.recipient_email)) OR lower(q.recipient_name) = lower(p.recipient_name))"
          t.built_from :outgoing_payments, :organizations, :transactions, :memberships
          t.from "outgoing_payments p LEFT JOIN organizations o ON o.id = p.organization_id #{before_and_after("p.method", "p.payment_id", "o", "p.usd_amount_cents", "p.state = 'pending'")}"
          %i[method payment_id url state amount_cents currency usd_amount_cents recipient_email created_by_id created_at].each { |name| t.column name, "p.#{name}" }
          %i[recipient_name purpose created_by organization_name].each { |name| t.user_written name, "p.#{name}" }
          t.column :organization_id, "p.organization_id"
          t.column :days_waiting, "CASE WHEN p.state = 'pending' THEN floor(date_part('epoch', now() - p.created_at) / 86400)::int END"
          t.column :worth_checking, flags(
            "First payment to this recipient"                 => "NOT EXISTS (SELECT 1 FROM outgoing_payments q WHERE #{same_recipient} AND q.created_at < p.created_at)",
            "Same amount to them within a week: a duplicate?" => "EXISTS (SELECT 1 FROM outgoing_payments q WHERE #{same_recipient} AND q.amount_cents = p.amount_cents AND q.created_at BETWEEN p.created_at - interval '7 days' AND p.created_at + interval '7 days')",
            "The sender is paying themselves"                 => "EXISTS (SELECT 1 FROM memberships m WHERE m.user_id = p.created_by_id AND m.organization_id = p.organization_id AND lower(m.user_name) = lower(p.recipient_name))",
            "Over $10,000"                                    => "COALESCE(p.usd_amount_cents, p.amount_cents) > 1000000",
            "The organization was below zero before this"     => "money.before_cents < 0",
            "The organization can't cover it"                 => "money.before_cents >= 0 AND money.after_cents < 0",
            "The organization is frozen"                      => "o.is_frozen",
            "The purpose is blank or very short"              => "length(COALESCE(p.purpose, '')) < 5"
          ), "Facts HCB checked, not a verdict. Based on what this agent can see"
          t.column :earlier_payments_to_them, "(SELECT count(*) FROM outgoing_payments q WHERE #{same_recipient} AND q.created_at < p.created_at)"
          t.user_written :organization_mission, "o.mission"
          t.column :organization_balance_cents, "o.balance_cents", "Right now. A waiting payment is usually taken off already, so judge one by the before and after columns"
          t.column :balance_before_cents, "money.before_cents", "What they had before this. Only while it's waiting"
          t.column :balance_after_cents, "money.after_cents", "What they have left if it's approved. Only while it's waiting"
          t.staff :organization_risk_level, "o.risk_level"
          t.column :organization_url, "o.url"
          t.user_written :organization_recent_transactions, recent("p.organization_id")
          t.example "SELECT method, payment_id, organization_name, recipient_name, usd_amount_cents, purpose, days_waiting, worth_checking FROM payment_reviews WHERE state = 'pending' ORDER BY created_at"
        end
      end

      def organization_profiles
        table(:organization_profiles, "One row per organization with its story: money, team, what's outstanding, latest activity, and `worth_checking`. Always filter by id or slug.") do |t|
          t.built_from :organizations, :transactions, :memberships, :transfers, :outgoing_payments, :card_grants, :reimbursement_reports, :comments
          t.from "organizations o"
          %i[id slug url website country state created_at parent_organization_id is_transparent is_demo is_frozen plan balance_cents uncharged_fees_cents member_count].each { |name| t.column name, "o.#{name}" }
          %i[name mission].each { |name| t.user_written name, "o.#{name}" }
          %i[risk_level labels point_of_contact].each { |name| t.staff name, "o.#{name}" }
          t.column :raised_cents, "COALESCE((SELECT sum(x.amount_cents) FROM transactions x WHERE x.organization_id = o.id AND x.amount_cents > 0 AND x.status NOT IN (#{MOVED})), 0)::bigint", "All money in, ever"
          t.column :spent_cents, "COALESCE((SELECT sum(x.amount_cents) FROM transactions x WHERE x.organization_id = o.id AND x.amount_cents < 0 AND x.status NOT IN (#{MOVED})), 0)::bigint", "All money out, ever"
          [30, 90].each do |days|
            t.column :"money_in_#{days}_days_cents", moved("o.id", ">", days)
            t.column :"money_out_#{days}_days_cents", moved("o.id", "<", days)
          end
          t.column :spending_by_type_90_days, "(SELECT jsonb_object_agg(y.type, y.total) FROM (SELECT x.type, sum(x.amount_cents) AS total FROM transactions x WHERE x.organization_id = o.id AND x.amount_cents < 0 AND x.date > now() - interval '90 days' AND x.status NOT IN (#{MOVED}) GROUP BY x.type) y)"
          t.column :missing_receipt_count, "(SELECT count(*) FROM transactions x WHERE x.organization_id = o.id AND x.is_missing_receipt)"
          t.column :team, "(SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', m.user_name, 'role', m.role) ORDER BY m.role, m.joined_at) FROM (SELECT * FROM memberships WHERE organization_id = o.id ORDER BY joined_at LIMIT 15) m)", "First 15. The rest are in memberships", kind: :user_written
          t.column :waiting, "jsonb_build_object('transfers', (SELECT count(*) FROM transfers x WHERE x.state = 'reviewing' AND (x.from_organization_id = o.id OR x.to_organization_id = o.id)), 'outgoing_payments', (SELECT count(*) FROM outgoing_payments x WHERE x.state = 'pending' AND x.organization_id = o.id), 'reimbursements', (SELECT count(*) FROM reimbursement_reports x WHERE x.state = 'reimbursement_requested' AND x.organization_id = o.id))", "For staff to decide"
          t.column :active_card_grants, "(SELECT count(*) FROM card_grants g WHERE g.organization_id = o.id AND g.state = 'active')"
          t.column :comment_count, "(SELECT count(*) FROM comments c WHERE c.record_type = 'organizations' AND c.record_id = o.id)"
          t.user_written :biggest_transactions_90_days, "(SELECT jsonb_agg(jsonb_build_object('date', x.date::date, 'amount_cents', x.amount_cents, 'memo', x.memo, 'type', x.type, 'url', x.url)) FROM (SELECT date, amount_cents, memo, type, url FROM transactions WHERE organization_id = o.id AND date > now() - interval '90 days' ORDER BY abs(amount_cents) DESC LIMIT 5) x)"
          t.user_written :recent_transactions, recent("o.id", 8)
          t.column :worth_checking, flags(
            "Its balance is below zero"                                 => "o.balance_cents < 0",
            "It's frozen"                                               => "o.is_frozen",
            "Over 10 transactions are missing receipts"                 => "(SELECT count(*) FROM transactions x WHERE x.organization_id = o.id AND x.is_missing_receipt) > 10",
            "It spent over 3 times its usual month in the last 30 days" => "#{moved("o.id", "<", 30)} < 0 AND o.created_at < now() - interval '120 days' AND abs(#{moved("o.id", "<", 30)}) > 3 * GREATEST(abs(#{moved("o.id", "<", 120)} - #{moved("o.id", "<", 30)}) / 3, 1)",
            "Nobody is on the team"                                     => "o.member_count = 0",
            "No mission is written"                                     => "COALESCE(o.mission, '') = ''"
          ), "Facts HCB checked, not a verdict. Based on what this agent can see"
          t.example "SELECT * FROM organization_profiles WHERE slug = 'hack-the-seas'"
        end
      end

      def user_profiles
        table(:user_profiles, "One row per person: their organizations, cards, spending, missing receipts and reports. Always filter by id, email or name.") do |t|
          t.built_from :users, :memberships, :cards, :transactions, :transfers, :reimbursement_reports, :card_grants
          t.from "users u"
          %i[id email is_teenager created_at].each { |name| t.column name, "u.#{name}" }
          t.user_written :name, "u.name"
          %i[url access_level is_locked cards_locked last_seen_at].each { |name| t.staff name, "u.#{name}" }
          t.user_written :organizations, "(SELECT jsonb_agg(jsonb_build_object('organization_id', m.organization_id, 'name', m.organization_name, 'role', m.role, 'joined_at', m.joined_at::date, 'url', m.url)) FROM memberships m WHERE m.user_id = u.id)"
          t.user_written :cards, "(SELECT jsonb_agg(jsonb_build_object('card_id', c.id, 'last4', c.last4, 'status', c.status, 'organization', c.organization_name, 'url', c.url)) FROM cards c WHERE c.user_id = u.id)"
          t.column :spent_90_days_cents, "COALESCE((SELECT sum(x.amount_cents) FROM transactions x WHERE x.author_id = u.id AND x.amount_cents < 0 AND x.date > now() - interval '90 days' AND x.status NOT IN (#{MOVED})), 0)::bigint"
          t.column :missing_receipt_count, "(SELECT count(*) FROM transactions x WHERE x.author_id = u.id AND x.is_missing_receipt)"
          t.column :transfers_requested, "(SELECT count(*) FROM transfers x WHERE x.requested_by_id = u.id)"
          t.column :reimbursement_reports, "(SELECT count(*) FROM reimbursement_reports x WHERE x.user_id = u.id)"
          t.column :card_grants, "(SELECT count(*) FROM card_grants x WHERE x.user_id = u.id)"
          t.user_written :recent_transactions, "(SELECT jsonb_agg(jsonb_build_object('date', x.date::date, 'amount_cents', x.amount_cents, 'memo', x.memo, 'organization', x.organization_name, 'url', x.url)) FROM (SELECT date, amount_cents, memo, organization_name, url FROM transactions WHERE author_id = u.id ORDER BY date DESC LIMIT 8) x)"
        end
      end

      # The same things the admin sidebar counts (Admin::Nav), as rows.
      def review_queue
        table(:review_queue, "Everything waiting for HCB staff, one row each, oldest first if you order by waiting_since. Start here for \"what needs my attention?\"") do |t|
          t.built_from :transfers, :outgoing_payments, :reimbursement_reports, :check_deposits, :applications, :payroll_positions, :payments, :g_suites, :organizations, :users
          t.from <<~SQL.squish
            (
              SELECT 'transfer' AS kind, 'transfer_reviews' AS look_in, id AS record_id, from_organization_id AS organization_id, from_organization || ' to ' || to_organization || COALESCE(': ' || memo, '') AS title, amount_cents, created_at AS waiting_since, review_url AS url FROM transfers WHERE state = 'reviewing'
              UNION ALL SELECT 'payment: ' || method, 'payment_reviews', payment_id, organization_id, organization_name || ' to ' || recipient_name || COALESCE(': ' || purpose, ''), COALESCE(usd_amount_cents, amount_cents), created_at, url FROM outgoing_payments WHERE state = 'pending'
              UNION ALL SELECT 'reimbursement', 'reimbursement_reports', id, organization_id, user_name || COALESCE(': ' || name, ''), total_cents, COALESCE(requested_at, created_at), url FROM reimbursement_reports WHERE state = 'reimbursement_requested'
              UNION ALL SELECT 'check deposit', 'check_deposits', id, organization_id, organization_name, amount_cents, created_at, url FROM check_deposits WHERE NOT is_submitted
              UNION ALL SELECT 'application', 'applications', id, NULL, name || COALESCE(': ' || left(description, 120), ''), annual_budget_cents, COALESCE(under_review_at, submitted_at, created_at), url FROM applications WHERE state = 'under_review'
              UNION ALL SELECT 'contractor', 'payroll_positions', id, NULL, title, NULL, created_at, url FROM payroll_positions WHERE aasm_state = 'under_review'
              UNION ALL SELECT 'payment to a payee', 'payments', id, NULL, purpose, amount_cents, COALESCE(under_review_at, created_at), url FROM payments WHERE aasm_state = 'under_review'
              UNION ALL SELECT 'google workspace', 'g_suites', id, event_id, domain, NULL, created_at, url FROM g_suites WHERE aasm_state IN ('creating', 'verifying')
            ) q LEFT JOIN organizations o ON o.id = q.organization_id
          SQL
          t.column :kind, "q.kind"
          t.column :look_in, "q.look_in", "The table with the details. Filter it by record_id"
          t.column :record_id, "q.record_id"
          t.user_written :title, "q.title"
          t.column :organization_id, "q.organization_id"
          t.user_written :organization_name, "o.name"
          t.column :organization_risk_level, "o.risk_level"
          t.column :amount_cents, "q.amount_cents"
          t.column :waiting_since, "q.waiting_since"
          t.column :days_waiting, "floor(date_part('epoch', now() - q.waiting_since) / 86400)::int"
          t.column :url, "q.url"
          t.example "SELECT kind, count(*), sum(amount_cents), max(days_waiting) FROM review_queue GROUP BY kind ORDER BY 4 DESC"
          t.example "SELECT * FROM review_queue ORDER BY waiting_since LIMIT 25"
        end
      end

    end

  end
end

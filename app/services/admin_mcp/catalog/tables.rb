# frozen_string_literal: true

module AdminMcp
  class Catalog
    # The tables that match how admins talk about HCB. Each one says who sees
    # which rows, so they work for staff, for someone pretending not to be an
    # admin, and for an agent limited to a few records.
    module Tables
      module_function

      def add_to(all)
        @all = all
        organizations
        public_pages
        people
        money
        outgoing_payments
        incoming_money
        cards
        reimbursements
        paperwork
        all
      end

      def table(name, about, group:)
        table = Table.new(name, about, group:)
        yield table
        @all[table.name] = table
      end

      def url(path) = "'#{Catalog.base_url}' || #{path}"

      # 'open' for 0 and so on, from the model's own enum.
      def enum(sql, mapping)
        "CASE #{sql} #{mapping.map { |name, value| "WHEN #{ActiveRecord::Base.connection.quote(value)} THEN '#{name}'" }.join(" ")} END"
      end

      # The name HCB shows for someone (User#name), which isn't always their legal one.
      def display_name(user) = "COALESCE(NULLIF(#{user}.preferred_name, ''), NULLIF(#{user}.full_name, ''), split_part(#{user}.email, '@', 1))"
      def person(id) = "(SELECT #{display_name("u")} FROM public.users u WHERE u.id = #{id})"
      def organization(id) = "(SELECT o.name FROM public.events o WHERE o.id = #{id})"
      def org_link(id, path = "") = "(SELECT #{url("'/' || o.slug || '#{path}'")} FROM public.events o WHERE o.id = #{id})"

      # A transaction's page needs an encoded id, which SQL can't work out.
      def transaction_link(id) = "'#{Cells::OPEN}link transactions.url #' || #{id} || '#{Cells::CLOSE}'"

      # HCB's ledger and balances skip items with no real or pending transaction
      # behind them, like an unpaid invoice (Ledger::Query#execute).
      def on_ledger = "(li.ct_count <> 0 OR li.cpt_count <> 0)"

      # What HCB shows and lets people spend: the ledger, less fees it hasn't
      # charged yet. Ledger#available_balance_cents in SQL.
      def balance(id)
        ledger = "COALESCE((SELECT sum(li.amount_cents) FROM public.ledgers l JOIN public.ledger_mappings m ON m.ledger_id = l.id AND m.on_primary_ledger JOIN public.ledger_items li ON li.id = m.ledger_item_id AND #{on_ledger} WHERE l.event_id = #{id}), 0)"
        "(#{ledger} - #{uncharged_fees(id)})::bigint"
      end

      # Ledger#fronted_fee_balance_cents in SQL. A fee credit can't be spent, so
      # it never goes below zero.
      def uncharged_fees(id)
        on_theirs = "FROM public.ledgers l JOIN public.ledger_mappings m ON m.ledger_id = l.id"
        pending = "LEFT JOIN public.canonical_pending_declined_mappings d ON d.canonical_pending_transaction_id = pt.id"
        rate = "COALESCE((SELECT CASE p.type #{Event::Plan.descendants.map { |plan| "WHEN '#{plan.name}' THEN #{plan.new.revenue_fee.to_d.to_s("F")}" }.join(" ")} END FROM public.event_plans p WHERE p.event_id = #{id} AND p.aasm_state = 'active' ORDER BY p.id DESC LIMIT 1), #{Event::Plan::FALLBACK_REVENUE_FEE.to_d.to_s("F")})"

        <<~SQL.squish
          GREATEST(ceil(
            COALESCE((SELECT sum(f.amount_cents_as_decimal) FROM public.fees f WHERE f.event_id = #{id}), 0)
            + COALESCE((SELECT sum(ct.amount_cents) #{on_theirs} JOIN public.canonical_transactions ct ON ct.ledger_item_id = m.ledger_item_id JOIN public.canonical_event_mappings cem ON cem.canonical_transaction_id = ct.id JOIN public.fees f ON f.canonical_event_mapping_id = cem.id AND f.reason = 'HACK CLUB FEE' WHERE l.event_id = #{id}), 0)
            + COALESCE((SELECT sum(pt.amount_cents) #{on_theirs} JOIN public.canonical_pending_transactions pt ON pt.ledger_item_id = m.ledger_item_id AND pt.raw_pending_bank_fee_transaction_id IS NOT NULL #{pending} WHERE l.event_id = #{id} AND d.id IS NULL AND NOT EXISTS (SELECT 1 FROM public.canonical_pending_settled_mappings s WHERE s.canonical_pending_transaction_id = pt.id)), 0)
            + COALESCE((SELECT sum(GREATEST(fronted.cents - COALESCE((SELECT sum(ct.amount_cents) FROM public.canonical_transactions ct WHERE ct.ledger_item_id = fronted.item), 0), 0)) FROM (SELECT pt.ledger_item_id AS item, sum(pt.amount_cents) AS cents #{on_theirs} JOIN public.canonical_pending_transactions pt ON pt.ledger_item_id = m.ledger_item_id AND pt.fronted AND pt.amount_cents > 0 AND NOT pt.fee_waived #{pending} WHERE l.event_id = #{id} AND d.id IS NULL GROUP BY pt.ledger_item_id) fronted), 0) * #{rate}
          ), 0)::bigint
        SQL
      end

      def linked_transaction(type, id) = "(SELECT li.id FROM public.ledger_items li WHERE li.linked_object_type = '#{type}' AND li.linked_object_id = #{id} LIMIT 1)"

      def organizations
        table(:organizations, "Every organization HCB runs money for. HCB's code calls these events.", group: "Organizations and people") do |t|
          t.from "public.events e"
          t.where "e.deleted_at IS NULL"
          t.rows { |access| access.condition(organization: "e.id") }
          t.column :id, "e.id"
          t.user_written :name, "e.name"
          t.column :slug, "e.slug"
          t.column :url, url("'/' || e.slug")
          t.user_written :mission, "e.description", "What it says it does"
          t.user_written :website, "e.website"
          t.column :country, enum("e.country", Event.countries)
          t.column :state, "e.aasm_state"
          t.column :created_at, "e.created_at"
          t.column :activated_at, "e.activated_at"
          t.column :parent_organization_id, "e.parent_id"
          t.column :is_transparent, "e.is_public", "Its ledger is public"
          t.column :is_demo, "e.demo_mode"
          t.column :is_frozen, "e.financially_frozen", "Can't move money"
          t.column :plan, "(SELECT regexp_replace(p.type, '^Event::Plan::', '') FROM public.event_plans p WHERE p.event_id = e.id AND p.aasm_state = 'active' ORDER BY p.id DESC LIMIT 1)"
          t.column :balance_cents, balance("e.id"), "What they can spend, as HCB shows it: the sum of their transactions less uncharged_fees_cents. Includes pending money out"
          t.column :uncharged_fees_cents, uncharged_fees("e.id"), "Fees HCB is owed but hasn't taken yet"
          t.column :member_count, "(SELECT count(*) FROM public.organizer_positions op WHERE op.event_id = e.id AND op.deleted_at IS NULL)"
          t.staff :risk_level, enum("e.risk_level", Event.risk_levels)
          t.staff :point_of_contact_id, "e.point_of_contact_id", "users.id of the HCB staff member"
          t.staff :point_of_contact, person("e.point_of_contact_id")
          t.staff :is_hidden, "e.hidden_at IS NOT NULL"
          t.staff :labels, "ARRAY(SELECT et.name FROM public.event_tags_events x JOIN public.event_tags et ON et.id = x.event_tag_id WHERE x.event_id = e.id ORDER BY et.name)", "Staff labels like Hackathon. See organization_labels"
          t.user_written :public_message, "e.public_message", "Shown on its public page"
          t.column :is_listed, "e.is_public AND e.is_indexable", "In HCB's public directory"
          t.column :donation_page_enabled, "e.donation_page_enabled"
          t.user_written :donation_page_message, "e.donation_page_message"
          t.user_written :donation_thank_you_message, "e.donation_thank_you_message"
          t.column :donation_reply_to_email, "e.donation_reply_to_email"
          t.column :donation_tiers_enabled, "e.donation_tiers_enabled"
          t.column :shows_recent_donors, "e.show_recent_donors"
          t.column :shows_top_donors, "e.show_top_donors"
          t.column :public_reimbursements_enabled, "e.public_reimbursement_page_enabled", "Anyone with the link can ask to be reimbursed"
          t.user_written :public_reimbursements_message, "e.public_reimbursement_page_message"
          t.column :reimbursements_need_peer_review, "e.reimbursements_require_organizer_peer_review"
          t.sensitive :address, Event, present: "e.address IS NOT NULL AND e.address NOT IN ('', 'N/A')"
        end

        table(:organization_labels, "Staff labels on organizations (Hackathon, Robotics Team, ...). Insert or delete rows to label one.", group: "Organizations and people") do |t|
          t.from "public.event_tags_events x JOIN public.event_tags et ON et.id = x.event_tag_id JOIN public.events e ON e.id = x.event_id AND e.deleted_at IS NULL"
          t.rows { |access| access.staff? && access.condition(organization: "x.event_id") }
          t.column :organization_id, "x.event_id"
          t.user_written :organization_name, "e.name"
          t.column :label, "et.name"
          t.column :url, url("'/' || e.slug")
        end

        table(:memberships, "Who is on which organization's team, and their role.", group: "Organizations and people") do |t|
          t.from "public.organizer_positions op JOIN public.events e ON e.id = op.event_id AND e.deleted_at IS NULL"
          t.where "op.deleted_at IS NULL"
          t.rows { |access| access.condition(organization: "op.event_id") }
          t.column :id, "op.id"
          t.column :user_id, "op.user_id"
          t.user_written :user_name, person("op.user_id")
          t.column :organization_id, "op.event_id"
          t.user_written :organization_name, "e.name"
          t.column :role, enum("op.role", OrganizerPosition.roles)
          t.column :is_signee, "op.is_signee", "Legally responsible for the organization"
          t.column :joined_at, "op.created_at"
          t.column :url, url("'/' || e.slug || '/team'")
        end

        table(:organization_invites, "Invitations to join a team. Insert a row (organization_id, email, role) to invite someone.", group: "Organizations and people") do |t|
          t.from "public.organizer_position_invites i JOIN public.events e ON e.id = i.event_id"
          t.where "i.deleted_at IS NULL"
          t.rows { |access| access.condition(organization: "i.event_id") }
          t.column :id, "i.id"
          t.column :organization_id, "i.event_id"
          t.user_written :organization_name, "e.name"
          t.column :user_id, "i.user_id"
          t.user_written :user_name, person("i.user_id")
          t.column :email, "(SELECT u.email FROM public.users u WHERE u.id = i.user_id)"
          t.column :role, enum("i.role", OrganizerPositionInvite.roles)
          t.column :sent_by_id, "i.sender_id"
          t.column :state, "CASE WHEN i.accepted_at IS NOT NULL THEN 'accepted' WHEN i.rejected_at IS NOT NULL THEN 'rejected' WHEN i.cancelled_at IS NOT NULL THEN 'canceled' ELSE 'waiting' END"
          t.column :created_at, "i.created_at"
          t.column :url, url("'/' || e.slug || '/team'")
        end

        table(:affiliations, "Programs an organization or application says it's part of: FIRST and VEX robotics team numbers, Hack Club chapters.", group: "Organizations and people") do |t|
          t.from "public.event_affiliations a LEFT JOIN public.events e ON a.affiliable_type = 'Event' AND e.id = a.affiliable_id"
          t.rows { |access| access.condition(organization: "e.id") }
          t.column :id, "a.id"
          t.column :organization_id, "e.id"
          t.user_written :organization_name, "e.name"
          t.column :application_id, "CASE WHEN a.affiliable_type = 'Event::Application' THEN a.affiliable_id END"
          t.column :program, "a.name", "first, vex, hack_club or destination_imagination"
          t.user_written :team_number, "a.metadata->>'team_number'"
          t.user_written :team_name, "a.metadata->>'team_name'"
          t.user_written :league, "a.metadata->>'league'"
          t.user_written :venue_name, "a.metadata->>'venue_name'"
          t.column :url, "CASE WHEN e.id IS NOT NULL THEN #{url("'/' || e.slug")} ELSE #{url("'/applications/' || a.affiliable_id")} END"
          t.example "SELECT organization_name, url FROM affiliations WHERE program = 'first' AND team_number = '1234'"
        end

        table(:program_organizations, "Groups of organizations staff put together, one row per organization in each group.", group: "Organizations and people") do |t|
          t.from "public.event_group_memberships m JOIN public.event_groups g ON g.id = m.event_group_id JOIN public.events e ON e.id = m.event_id"
          t.rows { |access| access.staff? && access.condition(organization: "m.event_id") }
          t.column :id, "m.id"
          t.column :group_id, "g.id"
          t.column :group_name, "g.name::text"
          t.column :organization_id, "e.id"
          t.user_written :organization_name, "e.name"
          t.column :url, url("'/' || e.slug")
        end

        table(:applications, "Requests to join HCB, before an organization exists.", group: "Organizations and people") do |t|
          t.from "public.event_applications a"
          t.rows { |access| access.condition(organization: "a.event_id", own: "a.user_id = #{access.user.id.to_i}") }
          t.column :id, "a.id"
          t.user_written :name, "a.name"
          t.user_written :description, "a.description"
          t.user_written :political_description, "a.political_description"
          t.column :state, "a.aasm_state"
          t.column :applicant_id, "a.user_id"
          t.user_written :applicant_name, person("a.user_id")
          t.column :organization_id, "a.event_id", "Set once it's approved"
          t.column :project_category, "a.project_category"
          t.column :annual_budget_cents, "a.annual_budget_cents"
          t.column :committed_amount_cents, "a.committed_amount_cents"
          t.user_written :funding_source, "a.funding_source"
          t.column :team_size, "a.team_size"
          t.column :is_teen_led, "a.teen_led"
          t.user_written :website, "a.website_url"
          t.user_written :referrer, "a.referrer"
          t.column :submitted_at, "a.submitted_at"
          t.column :under_review_at, "a.under_review_at"
          t.column :approved_at, "a.approved_at"
          t.column :rejected_at, "a.rejected_at"
          t.column :created_at, "a.created_at"
          t.column :url, url("'/applications/' || a.id")
          t.sensitive :address_line1, Event::Application, present: "a.address_line1 IS NOT NULL"
          t.sensitive :address_city, Event::Application, present: "a.address_city IS NOT NULL"
          t.sensitive :address_postal_code, Event::Application, present: "a.address_postal_code IS NOT NULL"
        end
      end

      # What anyone can open on HCB: organizations in Transparency Mode, with the
      # same things their public pages show. Only for people who aren't staff,
      # whose other tables stop at their own organizations.
      def public_pages
        table(:public_organizations, "Organizations with public ledgers, including ones your person isn't on. Only what anyone can see on their page.", group: "Organizations and people") do |t|
          t.from "public.events e"
          t.where "e.is_public AND e.deleted_at IS NULL"
          t.for_regular_users
          t.column :id, "e.id"
          t.user_written :name, "e.name"
          t.column :slug, "e.slug"
          t.column :url, url("'/' || e.slug")
          t.user_written :mission, "e.description"
          t.user_written :website, "e.website"
          t.user_written :public_message, "e.public_message"
          t.column :balance_cents, balance("e.id"), "What they can spend, after fees HCB hasn't charged yet"
          t.column :team, "ARRAY(SELECT #{display_name("u")} FROM public.organizer_positions op JOIN public.users u ON u.id = op.user_id WHERE op.event_id = e.id AND op.deleted_at IS NULL ORDER BY op.id)", "Names on its public team page", kind: :user_written
          t.column :created_at, "e.created_at"
        end

        table(:public_transactions, "Transactions on those public ledgers. Always filter by organization_id.", group: "Money") do |t|
          t.from "public.ledger_items li JOIN public.ledger_mappings m ON m.ledger_item_id = li.id AND m.on_primary_ledger JOIN public.ledgers l ON l.id = m.ledger_id JOIN public.events e ON e.id = l.event_id AND e.is_public AND e.deleted_at IS NULL"
          t.where on_ledger
          t.where "li.status IN ('pending', 'settled')"
          # Deposits that prove who owns a bank account, which public pages black out.
          t.where "NOT (ABS(li.amount_cents) < 100 AND li.linked_object_type IS NULL AND li.memo ILIKE ANY (ARRAY[#{Ledger::Item::ACCOUNT_VERIFICATION_MEMO_MATCHES.map { |text| ActiveRecord::Base.connection.quote("%#{text}%") }.join(", ")}]))"
          t.for_regular_users
          t.column :id, "li.id"
          t.column :organization_id, "e.id"
          t.user_written :organization_name, "e.name"
          t.column :date, "li.datetime"
          t.column :amount_cents, "li.amount_cents"
          t.user_written :memo, "li.memo"
          t.column :status, "li.status"
          t.column :url, url("'/' || e.slug || '/transactions'")
        end
      end

      def people
        table(:users, "People with an HCB account.", group: "Organizations and people") do |t|
          t.from "public.users u"
          # Themselves, and people on the organizations this agent can see.
          t.rows do |access|
            next nil unless access.filtered?

            ids = access.organization_ids || []
            conditions = []
            conditions << "u.id IN (SELECT op.user_id FROM public.organizer_positions op WHERE op.deleted_at IS NULL AND op.event_id IN (#{ids.join(", ")}))" if ids.any?
            conditions << "u.id = #{access.user.id.to_i}" unless access.limited?
            conditions.join(" OR ").presence || false
          end
          t.column :id, "u.id"
          t.user_written :name, display_name("u"), "What HCB calls them"
          t.column :full_name, "u.full_name", "Their legal name, if it's different", kind: :staff
          t.column :email, "u.email"
          t.column :is_teenager, "u.teenager", "From their birthday, which is hidden"
          t.column :created_at, "u.created_at"
          t.staff :access_level, enum("u.access_level", User.access_levels), "Staff are auditor, admin or superadmin"
          t.staff :is_locked, "u.locked_at IS NOT NULL"
          t.staff :locked_at, "u.locked_at"
          t.staff :cards_locked, "u.cards_locked", "For missing receipts"
          t.staff :joined_as_teenager, "u.joined_as_teenager"
          t.staff :is_verified, "u.verified"
          t.staff :last_seen_at, "(SELECT max(s.last_seen_at) FROM public.user_sessions s WHERE s.user_id = u.id AND s.impersonated_by_id IS NULL)", "On the website. For the mobile app, see app_connections"
          t.staff :url, url("'/users/' || u.id || '/admin'")
          t.sensitive :birthday, User, present: "u.birthday_ciphertext IS NOT NULL"
          t.sensitive :phone_number, User, present: "u.phone_number IS NOT NULL"
          t.sensitive :shipping_address, User, attribute: :home_address, present: "EXISTS (SELECT 1 FROM public.stripe_cardholders ch WHERE ch.user_id = u.id AND ch.stripe_billing_address_line1 IS NOT NULL)", note: "Their card billing address, usually home"
          t.withhold :session_token, :password, :totp_secret, :backup_codes, :webauthn_id, :login_code
        end

        table(:user_activity, "When people were on the website. Sampled, so count distinct user_id within a period.", group: "Usage") do |t|
          t.from "public.user_seen_at_histories h"
          t.column :id, "h.id"
          t.column :user_id, "h.user_id"
          t.column :was_teenager, "h.teenager"
          t.column :seen_from, "h.period_start_at"
          t.column :seen_until, "h.period_end_at"
          t.column :url, url("'/users/' || h.user_id || '/admin'")
          t.example "SELECT count(DISTINCT user_id) FROM user_activity WHERE was_teenager AND seen_until > now() - interval '30 days'"
        end

        table(:app_connections, "Which apps people signed in to with HCB and when each was last used. The mobile app is 'HCB Mobile'.", group: "Usage") do |t|
          t.from "public.api_tokens k LEFT JOIN public.oauth_applications a ON a.id = k.application_id"
          t.column :id, "k.id"
          t.column :user_id, "k.user_id"
          t.column :app_name, "a.name"
          t.column :connected_at, "k.created_at", "Apps renew every two hours, which makes a new row"
          t.column :last_used_at, "k.last_used_at", "Accurate to five minutes"
          t.column :is_revoked, "k.revoked_at IS NOT NULL"
          t.column :url, url("'/users/' || k.user_id || '/admin'")
          t.withhold :token, :refresh_token, :secret
          t.example "SELECT count(DISTINCT user_id) FROM app_connections WHERE app_name = 'HCB Mobile' AND COALESCE(last_used_at, connected_at) >= date_trunc('month', now())"
        end
      end

      def money
        table(:transactions, "The ledger: every movement of money, one row each. Negative is money out. `source_table` and `source_id` say which table has the details.", group: "Money") do |t|
          # Three kinds of ledger, kept apart so Postgres can use an index for
          # `WHERE organization_id = ...`. With one join and a COALESCE it would
          # read the whole ledger every time.
          t.from <<~SQL.squish
            (
              SELECT l.event_id AS organization_id, NULL::bigint AS grant_id, i.*
              FROM public.ledger_items i
              JOIN public.ledger_mappings m ON m.ledger_item_id = i.id AND m.on_primary_ledger
              JOIN public.ledgers l ON l.id = m.ledger_id AND l.event_id IS NOT NULL
              UNION ALL
              SELECT g.event_id, g.id, i.*
              FROM public.ledger_items i
              JOIN public.ledger_mappings m ON m.ledger_item_id = i.id AND m.on_primary_ledger
              JOIN public.ledgers l ON l.id = m.ledger_id
              JOIN public.card_grants g ON g.id = l.card_grant_id
              UNION ALL
              SELECT NULL::bigint, NULL::bigint, i.*
              FROM public.ledger_items i
              WHERE NOT EXISTS (SELECT 1 FROM public.ledger_mappings m JOIN public.ledgers l ON l.id = m.ledger_id WHERE m.ledger_item_id = i.id AND m.on_primary_ledger AND l.legal_entity_id IS NULL)
            ) li
            LEFT JOIN public.card_charges cc ON li.linked_object_type = 'CardCharge' AND cc.id = li.linked_object_id
          SQL
          t.where on_ledger
          t.rows do |access|
            access.condition(
              organization: "li.organization_id",
              card_grant: "li.grant_id",
              own: "EXISTS (SELECT 1 FROM public.stripe_cards sc JOIN public.stripe_cardholders ch ON ch.id = sc.stripe_cardholder_id WHERE sc.id = cc.stripe_card_id AND ch.user_id = #{access.user.id.to_i})"
            )
          end
          t.column :id, "li.id"
          t.column :url, transaction_link("li.id")
          t.column :organization_id, "li.organization_id", "NULL means nobody has said whose it is yet"
          t.user_written :organization_name, organization("li.organization_id")
          t.column :card_grant_id, "li.grant_id", "Set when it's on a card grant's own ledger"
          t.column :date, "li.datetime"
          t.column :amount_cents, "li.amount_cents"
          t.user_written :memo, "li.memo"
          t.column :type, "CASE li.linked_object_type #{{ "AchTransfer" => "ach", "Wire" => "wire", "PaypalTransfer" => "paypal", "WiseTransfer" => "wise", "Check" => "check", "IncreaseCheck" => "check", "CheckDeposit" => "check_deposit", "Disbursement::Outgoing" => "transfer_out", "Disbursement::Incoming" => "transfer_in", "Donation" => "donation", "Invoice" => "invoice", "CardCharge" => "card_charge", "BankFee" => "hcb_fee", "FeeRevenue" => "fee_revenue", "FeeReimbursementGroup" => "stripe_fee_refund", "StripeServiceFee" => "stripe_service_fee", "Reimbursement::ExpensePayout" => "reimbursement", "Reimbursement::PayoutHolding" => "reimbursement_holding" }.map { |from, to| "WHEN '#{from}' THEN '#{to}'" }.join(" ")} ELSE 'bank' END", "'bank' is a plain bank transaction"
          t.column :status, "li.status", "pending, settled, reversed, released, rejected, failed, canceled or declined"
          t.column :source_table, "CASE li.linked_object_type #{{ "AchTransfer" => "ach_transfers", "Wire" => "wires", "PaypalTransfer" => "paypal_transfers", "WiseTransfer" => "wise_transfers", "Check" => "lob_checks", "IncreaseCheck" => "checks", "CheckDeposit" => "check_deposits", "Disbursement::Outgoing" => "transfers", "Disbursement::Incoming" => "transfers", "Donation" => "donations", "Invoice" => "invoices", "CardCharge" => "card_charges", "BankFee" => "bank_fees", "FeeRevenue" => "fee_revenues" }.map { |from, to| "WHEN '#{from}' THEN '#{to}'" }.join(" ")} END"
          t.column :source_id, "li.linked_object_id"
          t.column :author_id, "li.author_id", "users.id of whoever spent or sent it"
          t.user_written :author_name, person("li.author_id")
          t.column :card_id, "cc.stripe_card_id"
          t.user_written :merchant, "COALESCE((SELECT r.stripe_transaction->'merchant_data'->>'name' FROM public.card_charge_raw_stripe_transactions x JOIN public.raw_stripe_transactions r ON r.id = x.raw_stripe_transaction_id WHERE x.card_charge_id = cc.id ORDER BY r.id DESC LIMIT 1), (SELECT p.stripe_transaction->'merchant_data'->>'name' FROM public.raw_pending_stripe_transactions p WHERE p.id = cc.raw_pending_stripe_transaction_id))"
          t.column :merchant_category, "cc.merchant_category"
          t.column :category, "(SELECT tc.slug FROM public.transaction_category_mappings tcm JOIN public.transaction_categories tc ON tc.id = tcm.transaction_category_id WHERE (tcm.categorizable_type = 'CanonicalTransaction' AND tcm.categorizable_id IN (SELECT ct.id FROM public.canonical_transactions ct WHERE ct.ledger_item_id = li.id)) OR (tcm.categorizable_type = 'CanonicalPendingTransaction' AND tcm.categorizable_id IN (SELECT cpt.id FROM public.canonical_pending_transactions cpt WHERE cpt.ledger_item_id = li.id)) ORDER BY tcm.categorizable_type DESC LIMIT 1)"
          t.column :receipt_count, "li.receipt_count"
          t.column :is_missing_receipt, "li.receipt_required AND li.marked_no_or_lost_receipt_at IS NULL AND li.receipt_count = 0"
          t.column :receipt_due_at, "li.receipt_due_at"
          t.column :comment_count, "li.not_admin_only_comment_count"
          t.staff :staff_comment_count, "li.comment_count - li.not_admin_only_comment_count"
          t.column :tags, "ARRAY(SELECT tg.label FROM public.ledger_items_tags x JOIN public.tags tg ON tg.id = x.tag_id WHERE x.ledger_item_id = li.id ORDER BY tg.label)", kind: :user_written
          t.column :pending_at, "li.pending_at"
          t.column :settled_at, "li.settled_at"
          t.column :created_at, "li.created_at"
        end

        table(:transfers, "Transfers between two organizations inside HCB. The code calls these disbursements. Insert a row to request one; set state to 'approved' or 'rejected' to decide one. To judge one, use transfer_reviews.", group: "Money") do |t|
          t.from "public.disbursements d"
          t.rows { |access| [access.condition(organization: "d.source_event_id"), access.condition(organization: "d.event_id")].then { |a, b| a && b ? "#{a} OR #{b}" : a } }
          t.column :id, "d.id"
          t.column :url, url("'/disbursements/' || d.id")
          t.staff :review_url, url("'/admin/' || d.id || '/disbursement_process'"), "Where staff approve it"
          t.column :state, "d.aasm_state", "'reviewing' is waiting for staff"
          t.column :amount_cents, "d.amount"
          t.user_written :memo, "d.name"
          t.column :from_organization_id, "d.source_event_id"
          t.user_written :from_organization, organization("d.source_event_id")
          t.column :to_organization_id, "d.event_id"
          t.user_written :to_organization, organization("d.event_id")
          t.column :type, "d.transfer_type"
          t.column :requested_by_id, "d.requested_by_id"
          t.user_written :requested_by, person("d.requested_by_id")
          t.column :decided_by_id, "d.fulfilled_by_id"
          t.column :is_card_grant, "d.destination_subledger_id IS NOT NULL OR d.source_subledger_id IS NOT NULL"
          t.column :scheduled_on, "d.scheduled_on"
          t.column :created_at, "d.created_at"
          t.column :approved_at, "d.pending_at"
          t.column :deposited_at, "d.deposited_at"
          t.column :rejected_at, "d.rejected_at"
        end

        table(:tags, "Labels an organization made for its own transactions.", group: "Money") do |t|
          t.from "public.tags g"
          t.rows { |access| access.condition(organization: "g.event_id") }
          t.column :id, "g.id"
          t.column :organization_id, "g.event_id"
          t.user_written :label, "g.label"
          t.column :url, org_link("g.event_id", "/settings/tags")
        end

        table(:transaction_tags, "Which tags are on which transactions. Insert or delete rows (transaction_id, tag_id) to tag.", group: "Money") do |t|
          t.from "public.ledger_items_tags x JOIN public.tags g ON g.id = x.tag_id"
          t.rows { |access| access.condition(organization: "g.event_id") }
          t.column :transaction_id, "x.ledger_item_id"
          t.column :tag_id, "x.tag_id"
          t.user_written :label, "g.label"
          t.column :url, transaction_link("x.ledger_item_id")
        end

        table(:comments, "Comments on transactions, reports, organizations and people. Staff-only ones have is_staff_only.", group: "Money") do |t|
          t.from "public.comments c LEFT JOIN public.ledger_mappings lm ON c.commentable_type = 'Ledger::Item' AND lm.ledger_item_id = c.commentable_id AND lm.on_primary_ledger LEFT JOIN public.ledgers l ON l.id = lm.ledger_id LEFT JOIN public.card_grants cg ON cg.id = l.card_grant_id"
          t.where "c.deleted_at IS NULL"
          t.rows do |access|
            condition = access.condition(organization: "COALESCE(l.event_id, cg.event_id)", card_grant: "l.card_grant_id")
            condition && !access.staff? ? "#{condition} AND NOT c.admin_only" : condition
          end
          t.column :id, "c.id"
          t.column :record_type, "CASE c.commentable_type WHEN 'Ledger::Item' THEN 'transactions' WHEN 'Event' THEN 'organizations' WHEN 'User' THEN 'users' WHEN 'Reimbursement::Report' THEN 'reimbursement_reports' WHEN 'Disbursement' THEN 'transfers' WHEN 'CardGrant' THEN 'card_grants' ELSE c.commentable_type END"
          t.column :record_id, "c.commentable_id"
          t.column :user_id, "c.user_id"
          t.user_written :user_name, person("c.user_id")
          t.encrypted :content, Comment, present: "c.content_ciphertext IS NOT NULL", note: "Encrypted, so WHERE can't search it"
          t.staff :is_staff_only, "c.admin_only"
          t.column :created_at, "c.created_at"
          t.column :url, "CASE c.commentable_type WHEN 'Ledger::Item' THEN #{transaction_link("c.commentable_id")} WHEN 'Reimbursement::Report' THEN #{url("'/reimbursement/reports/' || c.commentable_id")} WHEN 'User' THEN #{url("'/users/' || c.commentable_id || '/admin'")} WHEN 'Event' THEN #{org_link("c.commentable_id")} WHEN 'Disbursement' THEN #{url("'/disbursements/' || c.commentable_id")} WHEN 'CardGrant' THEN #{url("'/grants/' || c.commentable_id")} END"
        end

        table(:receipts, "Receipts people uploaded, and what HCB read off them.", group: "Money") do |t|
          t.from "public.receipts r LEFT JOIN public.ledger_mappings lm ON r.receiptable_type = 'Ledger::Item' AND lm.ledger_item_id = r.receiptable_id AND lm.on_primary_ledger LEFT JOIN public.ledgers l ON l.id = lm.ledger_id LEFT JOIN public.card_grants cg ON cg.id = l.card_grant_id"
          t.rows { |access| access.condition(organization: "COALESCE(l.event_id, cg.event_id)", card_grant: "l.card_grant_id", own: "r.user_id = #{access.user.id.to_i}") }
          t.column :id, "r.id"
          t.column :transaction_id, "CASE WHEN r.receiptable_type = 'Ledger::Item' THEN r.receiptable_id END"
          t.column :expense_id, "CASE WHEN r.receiptable_type = 'Reimbursement::Expense' THEN r.receiptable_id END"
          t.column :uploaded_by_id, "r.user_id"
          t.user_written :read_merchant, "r.extracted_merchant_name"
          t.column :read_total_cents, "r.extracted_total_amount_cents"
          t.column :read_date, "r.extracted_date"
          t.column :uploaded_how, enum("r.upload_method", Receipt.upload_methods)
          t.column :created_at, "r.created_at"
          t.encrypted :text, Receipt, attribute: :textual_content, present: "r.textual_content_ciphertext IS NOT NULL", note: "All the words on it. Encrypted, so WHERE can't search it"
          t.column :url, "CASE WHEN r.receiptable_type = 'Ledger::Item' THEN #{transaction_link("r.receiptable_id")} ELSE #{url("'/my/inbox'")} END"
        end
      end

      # The five ways money leaves HCB. outgoing_payments (Reviews) puts them together.
      def outgoing_payments
        payment(:ach_transfers, "ACH transfers to outside bank accounts.", "public.ach_transfers p", AchTransfer, amount: "p.amount", by: "p.creator_id", review: "ach_start_approval") do |t|
          t.user_written :recipient_name, "p.recipient_name"
          t.column :recipient_email, "p.recipient_email"
          t.user_written :bank_name, "p.bank_name"
          t.column :scheduled_on, "p.scheduled_on"
          t.sensitive :account_number, AchTransfer, present: "p.account_number_ciphertext IS NOT NULL"
          t.sensitive :routing_number, AchTransfer, present: "p.routing_number_ciphertext IS NOT NULL"
          t.sensitive :recipient_phone, AchTransfer, attribute: :recipient_tel, present: "p.recipient_tel IS NOT NULL"
        end
        payment(:checks, "Checks HCB mails.", "public.increase_checks p", IncreaseCheck, amount: "p.amount", by: "p.user_id", review: "increase_check_process") do |t|
          t.user_written :recipient_name, "p.recipient_name"
          t.column :recipient_email, "p.recipient_email"
          t.user_written :memo, "p.memo"
          t.column :check_number, "p.check_number"
          t.column :bank_status, "COALESCE(p.column_status, p.increase_status)"
          t.column :delivery_status, "p.column_delivery_status"
          t.sensitive :address_line1, IncreaseCheck, present: "p.address_line1 IS NOT NULL"
          t.sensitive :address_city, IncreaseCheck, present: "p.address_city IS NOT NULL"
          t.sensitive :address_zip, IncreaseCheck, present: "p.address_zip IS NOT NULL"
          t.example "SELECT id, amount_cents, recipient_name, created_at, url FROM checks WHERE state = 'approved' AND bank_status NOT IN ('deposited', 'settled', 'stopped', 'returned') ORDER BY created_at"
        end
        payment(:wires, "International wires.", "public.wires p", Wire, amount: "p.amount_cents", by: "p.user_id", review: "wire_process") do |t|
          t.column :currency, "p.currency"
          t.user_written :recipient_name, "p.recipient_name"
          t.column :recipient_email, "p.recipient_email"
          t.column :recipient_country, enum("p.recipient_country", Wire.recipient_countries)
          t.user_written :memo, "p.memo"
          t.user_written :return_reason, "p.return_reason"
          t.sensitive :account_number, Wire, present: "p.account_number_ciphertext IS NOT NULL"
          t.sensitive :bic_code, Wire, present: "p.bic_code_ciphertext IS NOT NULL"
          t.sensitive :address_line1, Wire, present: "p.address_line1 IS NOT NULL"
        end
        payment(:paypal_transfers, "PayPal payments.", "public.paypal_transfers p", PaypalTransfer, amount: "p.amount_cents", by: "p.user_id", review: "paypal_transfer_process") do |t|
          t.user_written :recipient_name, "p.recipient_name"
          t.column :recipient_email, "p.recipient_email"
          t.user_written :memo, "p.memo"
        end
        payment(:wise_transfers, "Wise payments abroad.", "public.wise_transfers p", WiseTransfer, amount: "p.amount_cents", by: "p.user_id", review: "wise_transfer_process") do |t|
          t.column :currency, "p.currency"
          t.column :usd_amount_cents, "COALESCE(p.usd_amount_cents, p.quoted_usd_amount_cents)"
          t.user_written :recipient_name, "p.recipient_name"
          t.column :recipient_email, "p.recipient_email"
          t.column :recipient_country, enum("p.recipient_country", WiseTransfer.recipient_countries)
          t.user_written :return_reason, "p.return_reason"
          t.sensitive :recipient_phone, WiseTransfer, attribute: :recipient_phone_number, present: "p.recipient_phone_number IS NOT NULL"
          t.sensitive :address_line1, WiseTransfer, present: "p.address_line1 IS NOT NULL"
        end
      end

      def payment(name, about, from, model, amount:, by:, review:)
        table(name, "#{about} Staff approve or reject these; 'pending' is waiting for them.", group: "Money out") do |t|
          t.from from
          t.rows { |access| access.condition(organization: "p.event_id") }
          t.column :id, "p.id"
          t.column :url, transaction_link(linked_transaction(model.name, "p.id"))
          t.staff :review_url, url("'/admin/' || p.id || '/#{review}'"), "Where staff approve it"
          t.column :organization_id, "p.event_id"
          t.user_written :organization_name, organization("p.event_id")
          t.column :state, "p.aasm_state"
          t.column :amount_cents, amount, ("In `currency`, not always dollars" if model.in?([Wire, WiseTransfer]))
          t.user_written :purpose, "p.payment_for", "What the sender says it's for"
          t.column :created_by_id, by
          t.user_written :created_by, person(by)
          t.column :approved_at, "p.approved_at"
          t.column :created_at, "p.created_at"
          yield t
        end
      end

      def incoming_money
        table(:donations, "Donations made through HCB.", group: "Money in") do |t|
          t.from "public.donations d"
          t.rows { |access| access.condition(organization: "d.event_id") }
          t.column :id, "d.id"
          t.column :url, url("'/donations/' || d.id")
          t.column :organization_id, "d.event_id"
          t.user_written :organization_name, organization("d.event_id")
          t.column :state, "d.aasm_state"
          t.column :amount_cents, "d.amount"
          t.user_written :donor_name, "d.name"
          t.column :donor_email, "d.email"
          t.column :is_anonymous, "d.anonymous", "The donor asked not to be named publicly"
          t.user_written :message, "d.message"
          t.column :recurring_donation_id, "d.recurring_donation_id"
          t.column :is_in_person, "d.in_person"
          t.user_written :referrer, "d.referrer"
          t.column :created_at, "d.created_at"
          t.withhold :stripe_client_secret, :url_hash, :ip_address
        end

        table(:invoices, "Invoices organizations send to their contacts.", group: "Money in") do |t|
          t.from "public.invoices i JOIN public.sponsors s ON s.id = i.sponsor_id"
          t.rows { |access| access.condition(organization: "s.event_id") }
          t.column :id, "i.id"
          t.column :url, url("'/invoices/' || i.id")
          t.column :organization_id, "s.event_id"
          t.user_written :organization_name, organization("s.event_id")
          t.column :state, "regexp_replace(i.aasm_state, '_v2$', '')"
          t.column :amount_cents, "i.item_amount"
          t.user_written :description, "i.item_description"
          t.column :contact_id, "s.id"
          t.user_written :contact_name, "s.name"
          t.column :due_date, "i.due_date"
          t.column :created_by_id, "i.creator_id"
          t.column :created_at, "i.created_at"
          t.sensitive :payer_account_number, Invoice, attribute: :payment_method_ach_credit_transfer_account_number, present: "i.payment_method_ach_credit_transfer_account_number_ciphertext IS NOT NULL"
        end

        table(:contacts, "The people and companies organizations invoice. The code calls these sponsors.", group: "Money in") do |t|
          t.from "public.sponsors s"
          t.rows { |access| access.condition(organization: "s.event_id") }
          t.column :id, "s.id"
          t.column :url, org_link("s.event_id", "/invoices")
          t.column :organization_id, "s.event_id"
          t.user_written :name, "s.name"
          t.column :email, "s.contact_email"
          t.column :created_at, "s.created_at"
          t.sensitive :address_line1, Sponsor, present: "s.address_line1 IS NOT NULL"
        end

        table(:check_deposits, "Checks organizations photographed to deposit.", group: "Money in") do |t|
          t.from "public.check_deposits c"
          t.rows { |access| access.condition(organization: "c.event_id") }
          t.column :id, "c.id"
          t.column :url, transaction_link(linked_transaction("CheckDeposit", "c.id"))
          t.column :organization_id, "c.event_id"
          t.user_written :organization_name, organization("c.event_id")
          t.column :amount_cents, "c.amount_cents"
          t.column :status, "c.increase_status"
          t.column :rejection_reason, "c.rejection_reason"
          t.column :is_submitted, "c.column_id IS NOT NULL OR c.increase_id IS NOT NULL"
          t.column :created_by_id, "c.created_by_id"
          t.column :created_at, "c.created_at"
        end
      end

      def cards
        table(:cards, "HCB cards. Set status to 'frozen' or 'active' to freeze or unfreeze one.", group: "Cards") do |t|
          t.from "public.stripe_cards c LEFT JOIN public.stripe_cardholders ch ON ch.id = c.stripe_cardholder_id"
          t.rows { |access| access.condition(organization: "c.event_id", card_grant: "(SELECT g.id FROM public.card_grants g WHERE g.stripe_card_id = c.id LIMIT 1)", own: "ch.user_id = #{access.user.id.to_i}") }
          t.column :id, "c.id"
          t.column :url, url("'/stripe_cards/' || c.id")
          t.column :organization_id, "c.event_id"
          t.user_written :organization_name, organization("c.event_id")
          t.column :user_id, "ch.user_id"
          t.user_written :user_name, person("ch.user_id")
          t.user_written :name, "c.name"
          t.column :last4, "c.last4"
          t.column :type, enum("c.card_type", StripeCard.card_types)
          t.column :status, "CASE WHEN c.stripe_status = 'inactive' AND c.initially_activated THEN 'frozen' WHEN c.stripe_status = 'inactive' THEN 'not activated' ELSE c.stripe_status END", "active, frozen, not activated or canceled"
          t.column :last_frozen_by_id, "c.last_frozen_by_id"
          t.column :cash_withdrawal_enabled, "c.cash_withdrawal_enabled"
          t.column :spending_limit_cents, "c.spending_limit_amount"
          t.column :card_grant_id, "(SELECT g.id FROM public.card_grants g WHERE g.stripe_card_id = c.id LIMIT 1)"
          t.column :created_at, "c.created_at"
          t.column :canceled_at, "c.canceled_at"
          t.sensitive :shipping_address, StripeCard, attribute: :stripe_shipping_address_line1, present: "c.stripe_shipping_address_line1 IS NOT NULL"
          t.withhold :card_number, :cvc, :ephemeral_key
        end

        table(:card_grants, "Cards given to one person for one purpose, with what they can be spent on.", group: "Cards") do |t|
          t.from "public.card_grants g LEFT JOIN public.ledgers l ON l.card_grant_id = g.id"
          t.rows { |access| access.condition(organization: "g.event_id", card_grant: "g.id", own: "g.user_id = #{access.user.id.to_i}") }
          t.column :id, "g.id"
          t.column :url, url("'/grants/' || g.id")
          t.column :organization_id, "g.event_id"
          t.user_written :organization_name, organization("g.event_id")
          t.column :user_id, "g.user_id"
          t.user_written :user_name, person("g.user_id")
          t.column :state, enum("g.status", CardGrant.statuses)
          t.column :amount_cents, "g.amount_cents"
          t.column :balance_cents, "COALESCE((SELECT sum(li.amount_cents) FROM public.ledger_mappings m JOIN public.ledger_items li ON li.id = m.ledger_item_id AND #{on_ledger} WHERE m.ledger_id = l.id AND m.on_primary_ledger), 0)::bigint"
          t.user_written :purpose, "g.purpose"
          t.user_written :instructions, "g.instructions"
          t.column :merchant_lock, "g.merchant_lock", "Stripe merchant ids it's limited to"
          t.column :category_lock, "g.category_lock"
          t.column :keyword_lock, "g.keyword_lock"
          t.column :has_restrictions, "COALESCE(g.merchant_lock, '') <> '' OR COALESCE(g.category_lock, '') <> '' OR COALESCE(g.keyword_lock, '') <> ''", "The grant's own locks. Its organization can also set defaults"
          t.column :is_one_time_use, "g.one_time_use"
          t.column :card_id, "g.stripe_card_id"
          t.column :sent_by_id, "g.sent_by_id"
          t.column :expires_on, "g.expiration_at"
          t.column :created_at, "g.created_at"
          t.sensitive :email, CardGrant, present: "g.email IS NOT NULL", note: "Where it was sent. users.email has the person's own"
        end
      end

      def reimbursements
        table(:reimbursement_reports, "Expense reports. 'reimbursement_requested' is waiting for staff.", group: "Reimbursements") do |t|
          t.from "public.reimbursement_reports r"
          t.where "r.deleted_at IS NULL"
          t.rows { |access| access.condition(organization: "r.event_id", own: "r.user_id = #{access.user.id.to_i}") }
          t.column :id, "r.id"
          t.column :url, url("'/reimbursement/reports/' || r.id")
          t.column :organization_id, "r.event_id"
          t.user_written :organization_name, organization("r.event_id")
          t.column :user_id, "r.user_id"
          t.user_written :user_name, person("r.user_id")
          t.user_written :name, "r.name"
          t.column :state, "r.aasm_state"
          t.column :currency, "r.currency"
          t.column :total_cents, "COALESCE((SELECT sum(e.amount_cents) FROM public.reimbursement_expenses e WHERE e.reimbursement_report_id = r.id AND e.deleted_at IS NULL), 0)::bigint"
          t.column :expense_count, "(SELECT count(*) FROM public.reimbursement_expenses e WHERE e.reimbursement_report_id = r.id AND e.deleted_at IS NULL)"
          t.column :maximum_amount_cents, "r.maximum_amount_cents"
          t.column :reviewer_id, "r.reviewer_id"
          t.column :submitted_at, "r.submitted_at"
          t.column :requested_at, "r.reimbursement_requested_at"
          t.column :approved_at, "r.reimbursement_approved_at"
          t.column :reimbursed_at, "r.reimbursed_at"
          t.column :rejected_at, "r.rejected_at"
          t.column :created_at, "r.created_at"
          t.example "SELECT date_trunc('month', reimbursed_at) AS month, avg(reimbursed_at - submitted_at) AS wait FROM reimbursement_reports WHERE state = 'reimbursed' GROUP BY 1 ORDER BY 1"
        end

        table(:reimbursement_expenses, "Each expense on a report.", group: "Reimbursements") do |t|
          t.from "public.reimbursement_expenses e JOIN public.reimbursement_reports r ON r.id = e.reimbursement_report_id AND r.deleted_at IS NULL"
          t.where "e.deleted_at IS NULL"
          t.rows { |access| access.condition(organization: "r.event_id", own: "r.user_id = #{access.user.id.to_i}") }
          t.column :id, "e.id"
          t.column :report_id, "r.id"
          t.column :url, url("'/reimbursement/reports/' || r.id")
          t.column :organization_id, "r.event_id"
          t.user_written :memo, "e.memo"
          t.user_written :description, "e.description"
          t.column :amount_cents, "e.amount_cents"
          t.column :state, "e.aasm_state"
          t.column :category, "e.transaction_category_slug"
          t.column :receipt_count, "(SELECT count(*) FROM public.receipts x WHERE x.receiptable_type = 'Reimbursement::Expense' AND x.receiptable_id = e.id)"
          t.column :approved_by_id, "e.approved_by_id"
          t.column :created_at, "e.created_at"
        end
      end

      def paperwork
        table(:contracts, "Agreements organizations and contractors sign.", group: "Paperwork") do |t|
          t.from "public.contracts c LEFT JOIN public.organizer_position_invites i ON c.contractable_type = 'OrganizerPositionInvite' AND i.id = c.contractable_id"
          t.where "c.deleted_at IS NULL"
          t.rows { |access| access.staff? && access.condition(organization: "i.event_id", contract: "c.id") }
          t.column :id, "c.id"
          t.column :type, "regexp_replace(c.type, '^Contract::', '')"
          t.column :state, "c.aasm_state"
          t.column :organization_id, "i.event_id"
          t.user_written :organization_name, organization("i.event_id")
          t.column :for_table, "c.contractable_type"
          t.column :for_id, "c.contractable_id"
          t.column :signed_at, "c.signed_at"
          t.column :voided_at, "c.void_at"
          t.column :created_at, "c.created_at"
          t.column :url, "COALESCE(#{org_link("i.event_id", "/team")}, #{url("'/admin/contracts'")})"
          t.sensitive :cosigner_email, Contract, present: "c.cosigner_email IS NOT NULL", note: "Usually a parent"
          t.withhold :signing_link
        end

        table(:announcements, "Posts organizations publish to their followers.", group: "Paperwork") do |t|
          t.from "public.announcements a"
          t.where "a.deleted_at IS NULL"
          t.rows { |access| access.condition(organization: "a.event_id") }
          t.column :id, "a.id"
          t.column :url, url("'/announcements/' || a.id")
          t.column :organization_id, "a.event_id"
          t.user_written :title, "a.title"
          t.user_written :content, "a.content", "As the editor saved it (Tiptap JSON)"
          t.column :state, "a.aasm_state"
          t.column :author_id, "a.author_id"
          t.column :published_at, "a.published_at"
          t.column :created_at, "a.created_at"
        end
      end

    end

  end
end

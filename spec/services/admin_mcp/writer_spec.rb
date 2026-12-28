# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::Writer do
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let_it_be(:event) { create(:event, name: "Lakeside Robotics", is_public: false, organizers: [admin]) }
  let_it_be(:other) { create(:event, name: "Northgate Makers", is_public: false) }
  let_it_be(:agent) { connect_agent(admin) }

  before_all do
    create(:governance_admin_transfer_limit, user: admin, amount_cents: 100_000_00)
    fund(event, 5_000_00)
  end

  def needs_approval?(sql, connection: agent) = submit(connection, sql).actions.map(&:needs_approval?).uniq == [true]

  describe "what needs a person (A2)" do
    let_it_be(:tag) { create(:tag, event:) }
    let_it_be(:public_event) { create(:event, name: "Open Org", is_public: true) }

    it "lets internal, reversible changes through" do
      item = fund(event, 1)
      expect(needs_approval?("UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}")).to be(false)
      expect(needs_approval?("UPDATE transactions SET memo = 'Venue' WHERE id = #{item.id}")).to be(false)
      expect(needs_approval?("INSERT INTO transaction_tags (transaction_id, tag_id) VALUES (#{item.id}, #{tag.id})")).to be(false)
      expect(needs_approval?("INSERT INTO comments (record_type, record_id, content) VALUES ('organizations', #{event.id}, 'Looks fine')")).to be(false)
    end

    it "asks for the same change when it would be public" do
      item = fund(public_event, 1)
      expect(needs_approval?("UPDATE transactions SET memo = 'Venue' WHERE id = #{item.id}")).to be(true)
    end

    it "asks when a comment reaches the team, or emails anyone" do
      auditor = create(:user, :make_auditor)
      expect(needs_approval?("INSERT INTO comments (record_type, record_id, content, is_staff_only) VALUES ('organizations', #{event.id}, 'Hello', false)")).to be(true)
      expect(needs_approval?("INSERT INTO comments (record_type, record_id, content) VALUES ('organizations', #{event.id}, 'Hi @#{auditor.email}')")).to be(true)
    end

    it "asks for money, access and organizations" do
      expect(needs_approval?("INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 100, 'Snacks')")).to be(true)
      expect(needs_approval?("INSERT INTO organization_invites (organization_id, email, role) VALUES (#{event.id}, 'sam@example.com', 'member')")).to be(true)
      expect(needs_approval?("UPDATE organizations SET is_frozen = true WHERE id = #{event.id}")).to be(true)
      expect(needs_approval?("INSERT INTO organizations (name) VALUES ('New One')")).to be(true)
    end

    it "can only be made stricter by the agent's person" do
      strict = connect_agent(admin, name: "Strict", action_rules: { "set_risk_level" => "approval", "create_transfer" => "blocked" })
      expect(needs_approval?("UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}", connection: strict)).to be(true)
      expect { submit(strict, "INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 100, 'Snacks')") }.to raise_error(AdminMcp::Error, /blocked/)
      expect(AdminMcp::Connection.new(user: admin, name: "x", application: agent.application, action_rules: { "create_transfer" => "allow" })).not_to be_valid
    end
  end

  describe "what it refuses" do
    it "never touches accounts, sign-in or history" do
      ["UPDATE users SET access_level = 'admin' WHERE id = #{admin.id}", "UPDATE users SET email = 'me@example.com' WHERE id = #{admin.id}", "DELETE FROM app_connections WHERE id = 1", "DELETE FROM history WHERE id = 1"].each do |sql|
        expect { submit(agent, sql) }.to raise_error(AdminMcp::Error, /can't/)
      end
    end

    it "won't change rows without saying which" do
      expect { submit(agent, "UPDATE organizations SET risk_level = 'high'") }.to raise_error(AdminMcp::Error, /WHERE/)
    end

    it "won't copy hidden or encrypted values into a request" do
      person = create(:user, birthday: Date.new(2009, 5, 4))
      expect { submit(agent, "INSERT INTO comments (record_type, record_id, content) SELECT 'organizations', #{event.id}, 'Born ' || birthday FROM users WHERE id = #{person.id}") }.to raise_error(AdminMcp::Error, /hidden or encrypted/)
    end

    it "tells the agent what it can do instead" do
      expect { submit(agent, "UPDATE organizations SET name = 'x' WHERE id = #{event.id}") }.to raise_error(AdminMcp::Error, /risk_level = 'moderate'/)
      expect { submit(agent, "DELETE FROM donations WHERE id = 1") }.to raise_error(AdminMcp::Error, /INSERT INTO feedback/)
    end

    it "needs a reason" do
      expect { submit(agent, "UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}", reason: " ") }.to raise_error(AdminMcp::Error, /why/)
    end

    it "checks HCB's own rules before anyone is asked to approve" do
      expect { submit(agent, "INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 99999999, 'Too much')") }.to raise_error(AdminMcp::Error, /only has \$/)
    end
  end

  it "gives an agent acting as a regular user only a regular user's actions" do
    pretending = connect_agent(admin, name: "Pretending", pretend_is_not_admin: true)
    disbursement = create(:disbursement, source_event: event, event: other)

    expect { submit(pretending, "UPDATE transfers SET state = 'approved' WHERE id = #{disbursement.id}") }.to raise_error(AdminMcp::Error, /regular user/)
    expect { submit(pretending, "UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}") }.to raise_error(AdminMcp::Error)
    expect { submit(pretending, "UPDATE organizations SET is_frozen = true WHERE id = #{other.id}") }.to raise_error(AdminMcp::Error, /No organizations you can see/)
  end

  it "keeps a limited agent's changes to its records, on every side of them" do
    limited = connect_agent(admin, name: "Limited", record_limits: { "organizations" => [event.id] })

    expect(submit(limited, "UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}").actions.size).to eq(1)
    expect { submit(limited, "INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 100, 'Out')") }.to raise_error(AdminMcp::Error, /limited/)
    expect { submit(limited, "INSERT INTO comments (record_type, record_id, content) VALUES ('organizations', #{other.id}, 'Hi')") }.to raise_error(AdminMcp::Error, /that you can see/)
    expect { submit(limited, "INSERT INTO organizations (name) VALUES ('New')") }.to raise_error(AdminMcp::Error, /limited/)
  end

  describe "turning statements into exact actions (A4)" do
    it "works out each row and value up front" do
      submission = submit(agent, "UPDATE organizations SET risk_level = CASE WHEN name LIKE 'Lake%' THEN 'high' ELSE 'zero' END WHERE id IN (#{event.id}, #{other.id})")
      expect(submission.actions.map(&:params)).to contain_exactly({ "id" => event.id, "risk_level" => "high" }, { "id" => other.id, "risk_level" => "zero" })
    end

    it "knows which steps need which" do
      submission = submit(agent, <<~SQL)
        INSERT INTO organizations (name) VALUES ('Lake City') RETURNING id AS city;
        UPDATE organizations SET is_frozen = false WHERE id = ref('city');
        UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id};
      SQL
      expect(submission.actions.map(&:depends_on)).to eq([[], [1], []])
      expect { submit(agent, "UPDATE organizations SET is_frozen = false WHERE id = ref('nope')") }.to raise_error(AdminMcp::Error, /earlier INSERT/)
    end
  end

  describe "asking twice (A17)" do
    let(:sql) { "INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 100, 'Snacks')" }

    it "gives back the first request for the same key, and refuses the key for anything else" do
      first = submit(agent, sql, idempotency_key: "abc")
      expect(submit(agent, sql, idempotency_key: "abc")).to eq(first)
      expect { submit(agent, sql.sub("100", "200"), idempotency_key: "abc") }.to raise_error(AdminMcp::Error, /something different/)
    end

    it "gives back the first request for the same change without a key, unless it's meant" do
      first = submit(agent, sql)
      expect(submit(agent, sql.sub("INSERT INTO", "insert  into"))).to eq(first)
      expect(submit(agent, sql, repeat: true)).not_to eq(first)
    end
  end
end

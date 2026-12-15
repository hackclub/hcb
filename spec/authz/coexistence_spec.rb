# frozen_string_literal: true

require "rails_helper"

# Checks each setting that lets Pundit and Action Policy run side by side.
RSpec.describe "Pundit and Action Policy side by side" do
  it "runs the gem versions the coexistence settings were written for" do
    expect([Pundit::VERSION, ActionPolicy::VERSION]).to eq(["2.5.2", "0.7.8"]),
                                                        "Re-check config/initializers/action_policy.rb and this spec, then update the versions here."
  end

  it "requires rule names to end in ?" do
    expect(ActionPolicy.enforce_predicate_rules_naming).to be(true)
  end

  describe "Pundit list scopes" do
    it "finds the Pundit scope for a relation" do
      expect(Comment.where(id: 0).policy_class).to eq(CommentPolicy)
      expect(Pundit::PolicyFinder.new(Comment.where(id: 0)).scope!).to eq(CommentPolicy::Scope)
    end

    it "runs policy_scope on a relation" do
      user = create(:user)

      expect { Pundit.policy_scope!(user, Comment.where(id: 0)).to_a }.not_to raise_error
    end
  end

  describe "Action Policy lookup" do
    let(:authz_expense_policy) { Class.new(ActionPolicy::Base) }

    it "ignores a model's Pundit policy_class hook" do
      expect(Reimbursement::Expense.new.policy_class).to eq(Reimbursement::ExpensePolicy)

      stub_const("Authz::Reimbursement::ExpensePolicy", authz_expense_policy)

      expect(ActionPolicy.lookup(Reimbursement::Expense.new, namespace: Authz, strict_namespace: true)).to eq(authz_expense_policy)
    end

    it "uses the parent model's policy for a subclass that shares its table" do
      stub_const("Authz::Reimbursement::ExpensePolicy", authz_expense_policy)

      expect(ActionPolicy.lookup(Reimbursement::Expense::Mileage.new, namespace: Authz, strict_namespace: true)).to eq(authz_expense_policy)
      expect(ActionPolicy.lookup(Reimbursement::Expense::Mileage.where(id: 0), namespace: Authz, strict_namespace: true)).to eq(authz_expense_policy)
    end

    it "never falls back to a Pundit policy outside Authz" do
      expect(defined?(EventPolicy)).to be_truthy
      hide_const("Authz::EventPolicy")

      expect { ActionPolicy.lookup(Event.new, namespace: Authz, strict_namespace: true) }
        .to raise_error(ActionPolicy::NotFound)
    end

    it "stays in Authz when the caller gives no namespace or another one" do
      hide_const("Authz::EventPolicy")

      expect { ActionPolicy.lookup(Event.new) }.to raise_error(ActionPolicy::NotFound)
      expect { ActionPolicy.lookup(Event.new, namespace: Api) }.to raise_error(ActionPolicy::NotFound)
      expect { ActionPolicy.lookup(:event) }.to raise_error(ActionPolicy::NotFound)

      authz_event_policy = Class.new(ActionPolicy::Base)
      stub_const("Authz::EventPolicy", authz_event_policy)

      expect(ActionPolicy.lookup(Event.new)).to eq(authz_event_policy)
      expect(ActionPolicy.lookup(:event)).to eq(authz_event_policy)
    end

    it "keeps a namespace inside Authz, without falling back to a broader policy" do
      authz_event_policy = Class.new(ActionPolicy::Base)
      stub_const("Authz::EventPolicy", authz_event_policy)
      stub_const("Authz::Narrow", Module.new)

      expect { ActionPolicy.lookup(Event.new, namespace: Authz::Narrow) }.to raise_error(ActionPolicy::NotFound)

      narrow_event_policy = Class.new(ActionPolicy::Base)
      stub_const("Authz::Narrow::EventPolicy", narrow_event_policy)

      expect(ActionPolicy.lookup(Event.new, namespace: Authz::Narrow)).to eq(narrow_event_policy)
    end

    it "stays in Authz for a check inside a policy" do
      outer = Class.new(ActionPolicy::Base) do
        authorize :user, allow_nil: true

        def show? = allowed_to?(:show?, Event.new)
      end
      hide_const("Authz::EventPolicy")

      expect { outer.new(nil, user: nil).apply(:show?) }.to raise_error(ActionPolicy::NotFound)

      stub_const("Authz::EventPolicy", Class.new(ActionPolicy::Base) do
        authorize :user, allow_nil: true

        def show? = true
      end)

      expect(outer.new(nil, user: nil).apply(:show?)).to be(true)
    end
  end

  describe Authz::NotAuthorized do
    let(:policy) { Class.new(ActionPolicy::Base) { authorize :user, allow_nil: true }.new(nil, user: nil) }

    def rescued?(error)
      raise error
    rescue Authz::NotAuthorized
      true
    rescue
      false
    end

    it "rescues either gem's denial" do
      expect(rescued?(Pundit::NotAuthorizedError.new)).to be(true)
      expect(rescued?(ActionPolicy::Unauthorized.new(policy, :show?))).to be(true)
    end

    it "doesn't rescue Action Policy's other errors, which are bugs rather than denials" do
      expect(rescued?(ActionPolicy::UnknownRule.new(policy, :shwo?))).to be(false)
      expect(rescued?(ActionPolicy::NotFound.new(Event.new))).to be(false)
    end

    # Once callers move to Action Policy, a rescue of Pundit's denial alone
    # stops catching anything.
    it "is what the app rescues, rather than Pundit's denial alone" do
      pundit_only = Rails.root.glob("{app,lib}/**/*.rb").flat_map do |path|
        File.readlines(path).each_with_index.filter_map do |line, index|
          next unless line.match?(/\brescue(_from)?\b.*Pundit::NotAuthorizedError/)
          next if line.include?("ActionPolicy::Unauthorized")

          "#{path.relative_path_from(Rails.root)}:#{index + 1}"
        end
      end

      expect(pundit_only).to be_empty, "rescue Authz::NotAuthorized instead of Pundit::NotAuthorizedError in #{pundit_only.join(", ")}"
    end
  end
end

# frozen_string_literal: true

require "rails_helper"

# Pundit and Action Policy run side by side while policies move to
# app/policies/authz. Each example checks one setting in
# config/initializers/action_policy.rb or AuthorizationCoexistence still does its
# job. If one fails after a gem upgrade, re-check that setting before changing
# the example.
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
    end

    it "never falls back to a Pundit policy outside Authz" do
      expect(defined?(EventPolicy)).to be_truthy

      expect { ActionPolicy.lookup(Event.new, namespace: Authz, strict_namespace: true) }
        .to raise_error(ActionPolicy::NotFound)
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
  end
end

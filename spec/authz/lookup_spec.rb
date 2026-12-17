# frozen_string_literal: true

require "rails_helper"

# Checks each setting in config/initializers/action_policy.rb.
RSpec.describe "Action Policy settings" do
  it "runs the gem version the settings were written for" do
    expect(ActionPolicy::VERSION).to eq("0.7.8"),
                                     "Re-check config/initializers/action_policy.rb and this spec, then update the version here."
  end

  it "requires rule names to end in ?" do
    expect(ActionPolicy.enforce_predicate_rules_naming).to be(true)
  end

  describe "Action Policy lookup" do
    let(:expense_policy) { Class.new(ActionPolicy::Base) }

    it "ignores a model's policy_class" do
      expense = Reimbursement::Expense.new
      expense.define_singleton_method(:policy_class) { Class.new(ActionPolicy::Base) }

      stub_const("Reimbursement::ExpensePolicy", expense_policy)

      expect(ActionPolicy.lookup(expense)).to eq(expense_policy)
    end

    it "uses the parent model's policy for a subclass that shares its table" do
      stub_const("Reimbursement::ExpensePolicy", expense_policy)

      expect(ActionPolicy.lookup(Reimbursement::Expense::Mileage.new)).to eq(expense_policy)
      expect(ActionPolicy.lookup(Reimbursement::Expense::Mileage.where(id: 0))).to eq(expense_policy)
    end

    it "uses the top-level policy whatever namespace the caller gives" do
      stub_const("EventPolicy", event_policy = Class.new(ActionPolicy::Base))
      stub_const("Api::V4::EventPolicy", Class.new(ActionPolicy::Base))
      stub_const("Narrow", Module.new)
      stub_const("Narrow::EventPolicy", Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Event.new)).to eq(event_policy)
      expect(ActionPolicy.lookup(:event)).to eq(event_policy)
      expect(ActionPolicy.lookup(Event.new, namespace: Api::V4)).to eq(event_policy)
      expect(ActionPolicy.lookup(Event.new, namespace: Narrow)).to eq(event_policy)
    end

    # Action Policy would start in a v4 controller's namespace (Api::V4) and
    # walk up through Api, so it would find a policy there first.
    it "never gives a v4 caller a policy in Api" do
      stub_const("EventPolicy", event_policy = Class.new(ActionPolicy::Base))
      stub_const("Api::EventPolicy", Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Event.new, namespace: Api::V4)).to eq(event_policy)
    end

    it "finds v3 policies only in Api::V3, without falling back to a top-level one" do
      expect(ActionPolicy.lookup(Event.new, namespace: Api::V3)).to eq(Api::V3::EventPolicy)
      expect(ActionPolicy.lookup(:event, namespace: Api::V3)).to eq(Api::V3::EventPolicy)

      expect(UserPolicy).to be_present
      expect { ActionPolicy.lookup(User.new, namespace: Api::V3) }.to raise_error(ActionPolicy::NotFound)
    end

    # Grape defines Api::V3.namespace, which Action Policy calls to walk up.
    it "answers NotFound for a v3 lookup that misses, including through a parent model" do
      stub_const("Reimbursement::ExpensePolicy", expense_policy)

      expect { ActionPolicy.lookup(Reimbursement::Expense::Mileage.new, namespace: Api::V3) }.to raise_error(ActionPolicy::NotFound)

      stub_const("Api::V3::Reimbursement::ExpensePolicy", v3_expense_policy = Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Reimbursement::Expense::Mileage.new, namespace: Api::V3)).to eq(v3_expense_policy)
    end

    # Policies now sit beside models, so a model's nested name mustn't resolve
    # to a top-level policy through the model's ancestors.
    it "doesn't mistake a top-level policy for one nested in a model" do
      stub_const("PlanPolicy", Class.new(ActionPolicy::Base))

      expect { ActionPolicy.lookup(Event::Plan.new) }.to raise_error(ActionPolicy::NotFound)
    end

    it "uses the nearest parent's policy when several models share a table" do
      stub_const("Event::PlanPolicy", Class.new(ActionPolicy::Base))
      stub_const("Event::Plan::FeeWaivedPolicy", fee_waived_policy = Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Event::Plan::HackClubHQ.new)).to eq(fee_waived_policy)
    end

    it "prefers a subclass's own policy to its parent's" do
      stub_const("Reimbursement::ExpensePolicy", expense_policy)
      stub_const("Reimbursement::Expense::MileagePolicy", mileage_policy = Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Reimbursement::Expense::Mileage.new)).to eq(mileage_policy)
      expect(ActionPolicy.lookup(Reimbursement::Expense::Fee.new)).to eq(expense_policy)
    end

    it "finds nothing for a record that isn't a model" do
      expect { ActionPolicy.lookup(Object.new) }.to raise_error(ActionPolicy::NotFound)
      expect { ActionPolicy.lookup(nil) }.to raise_error(ActionPolicy::NotFound)
    end

    it "never falls back to a policy for ApplicationRecord" do
      stub_const("ApplicationRecordPolicy", Class.new(ActionPolicy::Base))

      expect { ActionPolicy.lookup(Login.new) }.to raise_error(ActionPolicy::NotFound)
      expect { ActionPolicy.lookup(Login.where(id: 0)) }.to raise_error(ActionPolicy::NotFound)
    end

    # Models outside ApplicationRecord (PaperTrail, Doorkeeper, Blazer) aren't
    # ours to authorize.
    it "never falls back to a broad policy for a model outside ApplicationRecord",
       pending: "the STI parent lookup walks past ActiveRecord::Base for models not under ApplicationRecord" do
      stub_const("ActiveRecord::BasePolicy", Class.new(ActionPolicy::Base))
      stub_const("ObjectPolicy", Class.new(ActionPolicy::Base))

      expect { ActionPolicy.lookup(PaperTrail::Version.new) }.to raise_error(ActionPolicy::NotFound)
    end

    it "finds a relation's policy" do
      hide_const("EventPolicy")

      expect { ActionPolicy.lookup(Event.where(id: 0)) }.to raise_error(ActionPolicy::NotFound)

      stub_const("EventPolicy", event_policy = Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Event.where(id: 0))).to eq(event_policy)
    end

    it "uses top-level policies for a check inside a v3 policy" do
      stub_const("Api::V3::OuterPolicy", Class.new(ApplicationPolicy) do
        def show? = allowed_to?(:show?, Event.new)
      end)
      stub_const("EventPolicy", Class.new(ActionPolicy::Base) do
        authorize :user, allow_nil: true

        def show? = true
      end)
      stub_const("Api::V3::EventPolicy", Class.new(ActionPolicy::Base) do
        authorize :user, allow_nil: true

        def show? = false
      end)

      expect(Api::V3::OuterPolicy.new(nil, user: nil).apply(:show?)).to be(true)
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

    it "rescues a denial, with or without a policy" do
      expect(rescued?(ActionPolicy::Unauthorized.new(policy, :show?))).to be(true)
      expect(rescued?(Authz::Forbidden.new)).to be(true)
    end

    it "doesn't rescue Action Policy's other errors, which are bugs rather than denials" do
      expect(rescued?(ActionPolicy::UnknownRule.new(policy, :shwo?))).to be(false)
      expect(rescued?(ActionPolicy::NotFound.new(Event.new))).to be(false)
      expect(rescued?(ActionPolicy::AuthorizationContextMissing.new(:user))).to be(false)
      expect(rescued?(ActionPolicy::UnauthorizedAction.new("events", "show"))).to be(false)
    end

    it "rescues a subclass of a denial" do
      expect(rescued?(Class.new(ActionPolicy::Unauthorized).new(policy, :show?))).to be(true)
    end
  end
end

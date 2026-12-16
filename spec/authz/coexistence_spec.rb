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

    it "finds for every model's relation what Pundit finds by the model's name" do
      Rails.application.eager_load!

      ApplicationRecord.descendants.reject(&:abstract_class?).each do |model|
        policy = model.respond_to?(:policy_class) ? model.policy_class : "#{model.model_name}Policy".safe_constantize
        scope = policy && "#{policy}::Scope".safe_constantize

        [model.all, model.none, model.where(id: 0)].each do |relation|
          finder = Pundit::PolicyFinder.new(relation)

          expect(finder.policy).to eq(policy), "#{model}: expected #{policy.inspect}, found #{finder.policy.inspect}"
          expect(finder.scope).to eq(scope), "#{model}: expected #{scope.inspect}, found #{finder.scope.inspect}"
        end
      end
    end

    it "still raises Pundit's error for a relation whose model has no policy" do
      expect(Pundit::PolicyFinder.new(Metric.all).policy).to be_nil

      expect { Pundit.policy_scope!(create(:user), Metric.all) }.to raise_error(Pundit::NotDefinedError)
      expect { Pundit.policy!(create(:user), Metric.all) }.to raise_error(Pundit::NotDefinedError)
    end

    it "finds a namespaced Pundit policy for a relation" do
      expect(Pundit::PolicyFinder.new([:api, Event.where(id: 0)]).policy).to eq(Api::EventPolicy)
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

    it "rejects an Authz constant that points at a class outside Authz" do
      stub_const("Authz::EventPolicy", EventPolicy)

      expect { ActionPolicy.lookup(Event.new) }.to raise_error(ActionPolicy::NotFound)
      expect { ActionPolicy.lookup(:event) }.to raise_error(ActionPolicy::NotFound)
    end

    it "uses the nearest parent's policy when several models share a table" do
      stub_const("Authz::Event::PlanPolicy", Class.new(ActionPolicy::Base))
      stub_const("Authz::Event::Plan::FeeWaivedPolicy", authz_fee_waived_policy = Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Event::Plan::HackClubHQ.new)).to eq(authz_fee_waived_policy)
    end

    it "prefers a subclass's own policy to its parent's" do
      stub_const("Authz::Reimbursement::ExpensePolicy", authz_expense_policy)
      stub_const("Authz::Reimbursement::Expense::MileagePolicy", authz_mileage_policy = Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Reimbursement::Expense::Mileage.new)).to eq(authz_mileage_policy)
      expect(ActionPolicy.lookup(Reimbursement::Expense::Fee.new)).to eq(authz_expense_policy)
    end

    it "finds nothing for a record that isn't a model" do
      expect { ActionPolicy.lookup(Object.new) }.to raise_error(ActionPolicy::NotFound)
      expect { ActionPolicy.lookup(nil) }.to raise_error(ActionPolicy::NotFound)
    end

    it "never falls back to a policy for ApplicationRecord" do
      stub_const("Authz::ApplicationRecordPolicy", Class.new(ActionPolicy::Base))

      expect { ActionPolicy.lookup(Login.new) }.to raise_error(ActionPolicy::NotFound)
      expect { ActionPolicy.lookup(Login.where(id: 0)) }.to raise_error(ActionPolicy::NotFound)
    end

    # Models outside ApplicationRecord (PaperTrail, Doorkeeper, Blazer) aren't
    # ours to authorize.
    it "never falls back to a broad policy for a model outside ApplicationRecord",
       pending: "the STI parent lookup walks past ActiveRecord::Base for models not under ApplicationRecord" do
      stub_const("Authz::ActiveRecord::BasePolicy", Class.new(ActionPolicy::Base))
      stub_const("Authz::ObjectPolicy", Class.new(ActionPolicy::Base))

      expect { ActionPolicy.lookup(PaperTrail::Version.new) }.to raise_error(ActionPolicy::NotFound)
    end

    it "finds a relation's policy in Authz, not through Pundit's policy_class" do
      expect(Event.where(id: 0).policy_class).to eq(EventPolicy)
      hide_const("Authz::EventPolicy")

      expect { ActionPolicy.lookup(Event.where(id: 0)) }.to raise_error(ActionPolicy::NotFound)

      stub_const("Authz::EventPolicy", authz_event_policy = Class.new(ActionPolicy::Base))

      expect(ActionPolicy.lookup(Event.where(id: 0))).to eq(authz_event_policy)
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

    it "rescues either gem's denial, and a denial with no policy" do
      expect(rescued?(Pundit::NotAuthorizedError.new)).to be(true)
      expect(rescued?(ActionPolicy::Unauthorized.new(policy, :show?))).to be(true)
      expect(rescued?(Authz::Forbidden.new)).to be(true)
    end

    it "doesn't rescue Action Policy's other errors, which are bugs rather than denials" do
      expect(rescued?(ActionPolicy::UnknownRule.new(policy, :shwo?))).to be(false)
      expect(rescued?(ActionPolicy::NotFound.new(Event.new))).to be(false)
      expect(rescued?(ActionPolicy::AuthorizationContextMissing.new(:user))).to be(false)
      expect(rescued?(ActionPolicy::UnauthorizedAction.new("events", "show"))).to be(false)
    end

    it "doesn't rescue Pundit's other errors either" do
      expect(rescued?(Pundit::NotDefinedError.new)).to be(false)
      expect(rescued?(Pundit::AuthorizationNotPerformedError.new)).to be(false)
      expect(rescued?(Pundit::PolicyScopingNotPerformedError.new)).to be(false)
      expect(rescued?(Pundit::InvalidConstructorError.new)).to be(false)
    end

    it "rescues a subclass of either gem's denial" do
      expect(rescued?(Class.new(Pundit::NotAuthorizedError).new)).to be(true)
      expect(rescued?(Class.new(ActionPolicy::Unauthorized).new(policy, :show?))).to be(true)
    end

    # Once callers move to Action Policy, a rescue of Pundit's denial alone
    # stops catching anything.
    it "is what the app rescues, rather than Pundit's denial alone" do
      pundit_only = Rails.root.glob("{app,lib}/**/*.rb").flat_map do |path|
        File.readlines(path).each_with_index.filter_map do |line, index|
          next unless line.match?(/\brescue(_from)?\b.*Pundit::(NotAuthorizedError|Error)\b/)
          next if line.include?("ActionPolicy::Unauthorized")

          "#{path.relative_path_from(Rails.root)}:#{index + 1}"
        end
      end

      expect(pundit_only).to be_empty, "rescue Authz::NotAuthorized instead of Pundit::NotAuthorizedError in #{pundit_only.join(", ")}"
    end
  end
end

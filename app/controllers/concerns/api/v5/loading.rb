# frozen_string_literal: true

module Api
  module V5
    # How controllers load records and ask policies. Each helper answers in the
    # order that gives nothing away: a record the caller can't see doesn't exist,
    # and only then does it matter what they may do to it.
    module Loading
      extend ActiveSupport::Concern

      private

      # Loads a record by its public ID, or 404s when it doesn't exist or `rule`
      # says the caller can't see it. `param:` names the parameter the ID came
      # from, when it isn't the path.
      def find_visible!(model, id = params[:id], rule: :api_show?, param: nil)
        record = model.find_by_public_id(id)
        raise Api::V5::Error.not_found(param:) if record.nil? || !may_see?(record, rule)

        record
      end

      def may_see?(record, rule)
        authorize!(record, to: rule)
        true
      rescue ActionPolicy::Unauthorized
        false
      end

      # Says which organization the request acts on. 404s when the operation's
      # feature is off there.
      def acts_on(organization)
        require_feature!(current_operation.feature, organization) if current_operation.feature
        @acting_organization = organization
      end

      def acting_organization = @acting_organization

      def require_feature!(flag, organization, param: nil)
        raise Api::V5::Error.not_found(param:) unless feature_enabled?(flag, organization)
      end

      # An organization in demo mode isn't real yet, so nothing may be set up in it.
      def refuse_demo!(organization)
        raise organization_frozen if organization.demo_mode?
      end

      # No money may leave an organization that's frozen.
      def refuse_frozen!(organization)
        raise organization_frozen if organization.demo_mode? || organization.financially_frozen?
      end

      def organization_frozen
        Api::V5::Error.new(422, "organization_frozen", "This organization can't do this while it's frozen or in demo mode.")
      end

      def feature_enabled?(flag, organization, actor: current_operation.feature_actor)
        Flipper.enabled?(flag, actor == :user ? policy_user : organization)
      end

      # Asks the operation's rule (or another) about a record already loaded. 403
      # when the answer is no.
      def authorize_action!(record, to: nil, with: nil)
        authorize!(record, to: to || current_operation.rule, **{ with: }.compact)
      rescue ActionPolicy::Unauthorized
        raise Api::V5::Error.not_authorized
      end

      # Loads the record in the path and checks everything about it, in order: it
      # can be seen, its feature is on, the caller may do this, it isn't done
      # already, and its state allows it.
      #
      # `organization:` is the method that gives its organization. When the action
      # would change nothing, `show` is rendered straight away and nothing else
      # runs. The view finds the record under the object's name (@tag).
      def load!(model, organization: :event)
        record = find_visible!(model)
        instance_variable_set(:"@#{current_operation.object}", record)

        owner = current_operation.organization == :path ? record : record.try(organization)
        acts_on(owner) if owner

        check_action!(record)
        record
      end

      # What `load!` does after loading, for a record that was found another way.
      def check_action!(record)
        operation = current_operation
        authorize_action!(record) unless operation.get? && operation.rule == :api_show?
        finish_early if operation.noop_if && record.public_send(operation.noop_if)
        raise Api::V5::Error.invalid_state(record) if operation.state && !record.public_send(operation.state)
      end

      def finish_early
        render :show
        throw :done_early
      end

      # The rows of a list that the caller may see.
      #
      # With an organization, that's its rows: all of them for its readers, and for
      # anyone else their own (their card, their report) plus whatever is public.
      # Without one, it's what they can see as a member or as themselves, and never
      # something merely public, unless the operation is a `public_collection`.
      #
      # `scope:` picks another of the policy's relation scopes. `feature:` leaves
      # out organizations where a flag is off. `within:` narrows the relation to an
      # organization when that isn't simply its `event_id`. `with:` names the policy.
      def v5_scope(relation, organization: nil, scope: nil, feature: nil, within: nil, with: nil)
        @list_scoped = true
        skip_verify_authorized!

        policy = { with: }.compact
        own = authorized_scope(relation, type: :active_record_relation, as: scope || :default, **policy)
        own = with_feature(own, feature) if feature
        public_rows = -> { authorized_scope(relation, type: :active_record_relation, as: :public, scope_options: { organization: }, **policy) }

        if organization.nil?
          return own if scope || (policy_user && !current_operation.public_collection?)
          raise Api::V5::Error.invalid_request("organization_id is required without a token.", param: "organization_id") unless current_operation.public_collection?

          return either(relation, own, public_rows.call)
        end

        own = within ? within.call(own, organization) : own.where(event_id: organization.id)
        return own if scope || reads?(organization) || !public_scope?(relation, with)

        either(relation, own, public_rows.call)
      end

      def either(relation, one, other)
        ids = ->(rows) { rows.reorder(nil).select(relation.klass.arel_table[:id]) }

        relation.where(id: ids.call(one)).or(relation.where(id: ids.call(other)))
      end

      def reads?(organization)
        api_access.present? && api_access.organization_allowed?(organization) && Authz::Membership.role_at_least?(policy_user, organization, :reader)
      end

      def public_scope?(relation, with)
        policy = with || policy_for(record: relation.klass).class

        policy.scoping_handlers[:active_record_relation].key?(:public)
      end

      def with_feature(relation, flag)
        event_ids = relation.reorder(nil).distinct.pluck(:event_id)
        enabled = Event.where(id: event_ids).select { |event| Flipper.enabled?(flag, event) }

        relation.where(event_id: enabled)
      end

      # A parameter that names a user. `me` is the caller.
      def resolve_user_param!(name = :user_id)
        value = v5_params[name]
        return find_visible!(User, value, param: name.to_s) unless value == "me"
        raise Api::V5::Error.invalid_auth if policy_user.nil?

        policy_user
      end

      # 422 with the public names of the parameters at fault.
      def validate!(record)
        return if record.valid?

        raise Api::V5::Error.validation_failed(record, names: public_param_names)
      end

      # For an operation about the caller themselves, where there's nothing to ask
      # a policy.
      def authorization_not_needed! = skip_verify_authorized!

      def prepare_operation!
        hook = :"prepare_#{action_name}"
        return if current_operation.get?
        raise NotImplementedError, "#{self.class}##{hook} must load and authorize the record" unless respond_to?(hook, true)

        catch(:done_early) { send(hook) }
      end

      def validate_operation!
        hook = :"validate_#{action_name}"
        return send(hook) if respond_to?(hook, true)
        return unless current_operation.confirmed? || current_operation.payment_amount.is_a?(Symbol) && current_operation.payment_amount != :none

        raise NotImplementedError, "#{self.class}##{hook} must check the request before anyone is asked to approve it"
      end

      # A bug, not the caller's fault: nobody checked who may see the list, or
      # which organization this is for.
      def verify_list_scoped
        raise "#{current_operation.id} didn't call v5_scope" if current_operation.paginated? && !@list_scoped
        raise "#{current_operation.id} didn't call acts_on" if current_operation.organization != :none && @acting_organization.nil?
      end

      def render_deleted(record, object: current_operation.object)
        @deleted = { id: record.public_id, object: }
        render "api/v5/shared/deleted"
      end

      def emit_location(url)
        response.headers["Location"] = url
      end

    end
  end
end

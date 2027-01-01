# frozen_string_literal: true

class ApplicationPolicy < Authz::Base
  authorize :user, allow_nil: true
  # Authz::ApiAccess in v4, nil on the web.
  authorize :api, optional: true
  # The signed-in User::Session on the web; nil in v4 and in Authz.for unless passed.
  authorize :user_session, optional: true

  # Who may see each field of the record that needs a rule:
  #
  #   public_field :purpose                 anyone who can see the record
  #   sensitive :email, with: :view_email?  whoever that rule allows
  #   secret :token                         never shown back once issued
  #   api_field :address, with: :view?      like sensitive, but only in the v5 API
  #
  # `scope:` on a sensitive field also asks for that scope of a v5 API token.
  #
  # A secret still leaves once, where it's issued (the OAuth token response,
  # an emailed link), and models read it for their own methods.
  #
  # spec/authz/field_declarations_spec.rb fails for an encrypted or
  # sensitive-looking column that isn't declared, and spec/support/
  # sensitive_fields.rb for a view that shows a sensitive one its rule
  # didn't allow.
  class_attribute :field_rules, instance_writer: false, default: {}.freeze
  class_attribute :field_scopes, instance_writer: false, default: {}.freeze

  # Fields only the v5 API declares a rule for. Pages that show them ask others.
  class_attribute :api_fields, instance_writer: false, default: [].freeze

  # The <resource> of the `admin:<resource>:<level>` token scopes that cover this
  # policy's records in the v5 API.
  class_attribute :admin_resource_name, instance_writer: false

  class << self
    def public_field(*fields) = declare_fields(fields, :public)
    def secret(*fields) = declare_fields(fields, :secret)

    def admin_resource(name) = self.admin_resource_name = name.to_s

    def sensitive(*fields, with:, scope: nil)
      raise ArgumentError, "with: must name a rule, like :view_email?" unless with.is_a?(Symbol) && with.end_with?("?")

      declare_fields(fields, with)
      self.field_scopes = field_scopes.except(*fields).merge(scope ? fields.index_with { scope } : {}).freeze
    end

    # For a field that pages already show by other rules, or that isn't a method of
    # the model. Without a rule, anyone who can see the record sees it.
    def api_field(*fields, with: nil, scope: nil)
      with ? sensitive(*fields, with:, scope:) : public_field(*fields)
      self.api_fields = (api_fields + fields).freeze
    end

    # The model whose fields this policy declares. Override when the
    # policy's name doesn't match it.
    def record_class = name.delete_suffix("Policy").constantize

    private

    def declare_fields(fields, rule)
      self.field_rules = field_rules.merge(fields.index_with { rule }).freeze
    end

  end

  # Shared rules for feature rules to alias to, like
  # `alias_rule :view_donor_email?, to: :auditor_or_reader?`. Views and
  # controllers ask the feature rule, never these.
  #
  # auditor_or_reader? is org data: what the record's team can see, and so
  # can auditors. Never a person's own information (phone, address, tax
  # details): give that a rule of its own that names who can see it.
  def auditor_or_reader? = staff?(:read) || reader?
  def admin_or_member? = staff?(:write) || member?
  def admin_or_manager? = staff?(:write) || manager?
  # Staff only: auditors (admins count), or admins.
  def auditor? = staff?(:read)
  def admin? = staff?(:write)
  # Superadmins on a session that isn't impersonating them, whether or not
  # they're pretending not to be admin. No one without a session (v4, Authz.for).
  def superadmin? = user.present? && user.superadmin? && user_session.present? && !user_session.impersonated?

  # Whether the v5 API may say that the record exists, and show its public
  # fields. Usually that's who can open its page. Override it where the API shows
  # a public version of a record whose page is private.
  def api_show? = show?

  # A v5 token limited to some organizations is no one anywhere else, even for
  # rules about the person: a cardholder, an invitee, whoever filed a report.
  prepend(Module.new do
    def user
      return super unless api&.organization_limited?
      return super if @asking_token_organizations

      # The record may have changed organization since the last rule
      events = asking_token_organizations { token_organizations }
      events.empty? || events.any? { |event| api.organization_allowed?(event) } ? super : nil
    end
  end)

  # `allowed_to?` inside a rule looks up top-level policies, even from an
  # Api::V3 policy.
  def authorization_namespace = nil
  def authorization_strict_namespace = true

  def field_visible?(field)
    rule = field_rules.fetch(field) { raise ArgumentError, "#{self.class.name} doesn't declare #{field}" }

    case rule
    when :public then true
    when :secret then false
    else
      scope = field_scopes[field]
      apply(rule) && (scope.nil? || api.nil? || api.scope?(scope))
    end
  end

  private

  # :read is auditors and admins, :write is admins. v4 ignores "pretend not
  # to be admin" and needs the matching token scope, like ApiAdminContext.
  def staff?(access)
    raise ArgumentError, access unless access.in?(%i[read write])
    return false if user.nil?

    has_role = access == :write ? user.admin?(override_pretend: api.present?) : user.auditor?(override_pretend: api.present?)
    has_role && (api.nil? || api.admin_scope?(access, admin_resource_name))
  end

  # Admins hold every role, but nobody holds one on a record with no org,
  # not even admins.
  #
  # FOR NOW, while policies convert 1:1 from Pundit. When each policy is
  # reworked, admins come out of role checks (rules ask staff? themselves)
  # and the no-org guard goes with them.
  def reader?(event = membership_event) = role?(event, :reader)
  def member?(event = membership_event) = role?(event, :member)
  def manager?(event = membership_event) = role?(event, :manager)

  def role?(event, role)
    return false if event.blank?
    return false if api && !api.organization_allowed?(event)

    staff?(:write) || Authz::Membership.role_at_least?(user, event, role)
  end

  def membership_event = record.event

  # The organizations the record belongs to, for a token limited to some of them.
  # Override it for a record with none, like a user, or with two, like a transfer.
  def token_organizations
    return [] if record.nil? || record.is_a?(Class) || record.is_a?(ActiveRecord::Relation)
    return [record] if record.is_a?(Event)

    [membership_event].compact
  end

  def asking_token_organizations
    @asking_token_organizations = true
    yield
  ensure
    @asking_token_organizations = false
  end

  # The user for model methods that check staff themselves (Event#visible_subevents
  # asks auditor?). In v4 that's an ApiAdminContext, whose staff checks need the
  # token's admin scopes.
  #
  # FOR NOW, like the no-org guard: goes when those methods take staff? instead.
  def scoped_user = user && api ? ::ApiAdminContext.new(user, api.token, resource: api.resource) : user

end

# frozen_string_literal: true

module AdminMcpService
  # Classifies every model and attribute for R2 (never return credentials),
  # R7 (redact sensitive fields until human approval in HCB), and North Star #3
  # (separate untrusted user-generated content from HCB system facts).
  #
  # Integrates directly with HCB's ActionPolicy `ApplicationPolicy.field_rules`
  # and layers fail-safe heuristics for undeclared fields (matching
  # spec/authz/field_declarations_spec.rb).
  module FieldClassifier
    # R2: Models that hold credentials, sessions, console audits, or auth secrets
    # are NEVER discoverable, queryable, or requestable via Admin MCP.
    FORBIDDEN_MODEL_PREFIXES = %w[
      ApiToken
      AdminMcp::
      Doorkeeper::
      User::Session
      User::Totp
      User::BackupCode
      User::EmailUpdate
      WebauthnCredential
      Login
      LoginCode
      Console1984::
      Audits1984::
      Flipper::
      Ahoy::
    ].freeze

    # R2: Any column matching these patterns is hard-blocked everywhere.
    CREDENTIAL_NAME_REGEX = /(?:_ciphertext|_bidx|_digest)\z|password|secret|(?:\A|_)token(?:\z|_)|totp|backup_code|webauthn|private_key|api_key|access_key|auth_code|session_id|login_code|verification_code/i

    # R7: Sensitive personal/financial fields that must be hidden until human approval.
    # Matches HCB's own spec/authz/field_declarations_spec.rb sensitive patterns.
    SENSITIVE_NAME_REGEX = /account_number|routing_number|routing|bic_code|iban|ssn|tax_id|\btin\b|birthday|date_of_birth|\bdob\b|address|street|postal_code|\bzip\b|phone|(?:\A|_)tel\z|recipient_information/i
    NOT_SENSITIVE_REGEX = /_at\z|(?<!tax)_id\z|_check\z|verified|bypassed|enabled|notification|should_be|email_domain/i

    # North Star #3: Fields containing user-authored or external text that could carry
    # prompt-injection payloads. Returned strictly under `untrusted_content`, never `facts`.
    UGC_FIELD_NAMES = %w[
      memo custom_memo description purpose mission bio content body notes
      payment_for message reason textual_content extracted_text public_message
      application_notes merchant_name name full_name recipient_name sponsor_name
      comment label title subject instructions invite_message
    ].to_set.freeze

    module_function

    def forbidden_model?(model_class)
      return true unless model_class.is_a?(Class) && model_class < ApplicationRecord
      return true if model_class.abstract_class?

      name = model_class.name.to_s
      FORBIDDEN_MODEL_PREFIXES.any? { |prefix| name == prefix || name.start_with?(prefix) }
    end

    # Returns one of:
    # - :forbidden  (R2 credential — never exposed, never requestable)
    # - :sensitive  (R7 — hidden until approved in HCB, and only if viewer's policy allows)
    # - :ugc        (North Star #3 — untrusted user-generated content)
    # - :fact       (HCB-owned system fact)
    def classify(model_class, field_name, policy_class: nil)
      return :forbidden if forbidden_model?(model_class)

      fname = field_name.to_s
      return :forbidden if fname.match?(CREDENTIAL_NAME_REGEX)

      policy_class ||= policy_class_for(model_class)
      rule = field_rule_for(policy_class, fname.to_sym)

      return :forbidden if rule == :secret
      return :sensitive if rule.is_a?(Symbol) && rule != :public

      # Defense-in-depth for Lockbox/AR encrypted attributes not yet declared in a policy
      encrypted_attrs = encrypted_attribute_names(model_class)
      if encrypted_attrs.include?(fname)
        # Comment#content is encrypted UGC, not a credential; anything else encrypted defaults to sensitive
        return :ugc if model_class == Comment && fname == "content"
        return :sensitive
      end

      if fname.match?(SENSITIVE_NAME_REGEX) && !fname.match?(NOT_SENSITIVE_REGEX)
        return :sensitive
      end

      return :ugc if UGC_FIELD_NAMES.include?(fname)

      :fact
    end

    # Checks whether the current effective user could see this sensitive field themselves in HCB (R7).
    # Users can NEVER approve revealing something they aren't allowed to see themselves.
    def viewer_may_see_sensitive?(context:, record:, field_name:, policy_class: nil)
      fname = field_name.to_s
      policy_class ||= policy_class_for(record.class)
      rule = field_rule_for(policy_class, fname.to_sym)

      if rule.is_a?(Symbol) && rule != :public && rule != :secret
        return context.allowed_to?(rule, record, with: policy_class)
      end

      # Fallback for undeclared sensitive columns:
      # Staff (not pretending) or owner of the record may see/approve it; regular users on other records cannot.
      return true if context.effective_user.auditor?
      return true if record.is_a?(User) && record.id == context.effective_user.id
      if record.respond_to?(:event) && record.event.present?
        return Authz::Membership.role_at_least?(context.effective_user, record.event, :manager)
      end

      false
    end

    def policy_class_for(model_class)
      return nil unless model_class.respond_to?(:name) && model_class.name.present?

      "#{model_class.name}Policy".safe_constantize ||
        (model_class.superclass < ApplicationRecord ? policy_class_for(model_class.superclass) : nil)
    end

    def field_rule_for(policy_class, field_sym)
      return nil unless policy_class && policy_class.respond_to?(:field_rules)

      policy_class.field_rules[field_sym]
    end

    def encrypted_attribute_names(model_class)
      names = []
      names.concat((model_class.try(:lockbox_attributes)&.keys || []).map(&:to_s))
      names.concat((model_class.try(:encrypted_attributes) || []).map(&:to_s))
      names.uniq
    end
  end
end

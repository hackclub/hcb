# frozen_string_literal: true

# Catches views that show a sensitive field without its policy rule saying
# yes. It runs in every spec that renders a page or an API response, so a
# field needs no spec of its own: declare it with `sensitive` in its policy.
#
# A view may show a declared field only after the same request has asked the
# field's rule about that record, usually with `allowed_to?(:rule?, record)`
# in the view, and the rule said yes. Otherwise the spec fails with
# SensitiveFields::Leak, naming the template, the field and the rule. So any
# spec that renders the field checks it, whoever is signed in.
#
# Not checked: reads outside views (controllers, jobs), mailer views, records
# that aren't saved yet (a form showing back what someone typed), and reads
# that skip the attribute reader, like `read_attribute`.
module SensitiveFields
  class Leak < StandardError; end

  def self.guard(policy, *fields, visible_if:)
    rule = visible_if
    model = policy.record_class

    # Every check reaches the rule through apply_r: allowed_to? and
    # authorize!. Keep the answer for this request.
    policy.prepend(Module.new do
      define_method(:apply_r) do |asked|
        super(asked).tap { |result| SensitiveFields.answers[[record, rule]] = result.value if asked == rule }
      end
    end)

    model.prepend(Module.new do
      fields.each do |field|
        define_method(field) do |*args, **kwargs, &block|
          super(*args, **kwargs, &block).tap { |value| SensitiveFields.check(self, field, policy, rule, value) }
        end
      end
    end)
  end

  def self.check(record, field, policy, rule, value)
    controller, template = views.last
    return if controller.nil? || value.blank? || record.new_record?

    key = [record, rule]
    return if answers[key]

    reason = answers.key?(key) ? "but #{policy.name}##{rule} denies this viewer" : "without asking #{policy.name}##{rule} first"
    raise Leak, "#{template} shows #{record.class.name}##{field} #{reason}. " \
                "Show it only inside `if allowed_to?(:#{rule}, record)`."
  end

  # Rule answers for the request on this thread, by record and rule.
  def self.answers
    ActiveSupport::IsolatedExecutionState[:sensitive_field_answers] ||= {}
  end

  # Templates rendering on this thread, innermost last, with their controller.
  def self.views
    ActiveSupport::IsolatedExecutionState[:sensitive_field_views] ||= []
  end

  # Each request starts with no answers.
  ActionController::Metal.prepend(Module.new do
    def dispatch(...)
      SensitiveFields.answers.clear
      super
    end
  end)

  ActionView::Template.prepend(Module.new do
    def render(view, *args, **kwargs, &block)
      controller = view.try(:controller)
      # Mailer views aren't checked.
      return super unless controller.is_a?(ActionController::Metal)

      SensitiveFields.views.push([controller, short_identifier])
      begin
        super
      ensure
        SensitiveFields.views.pop
      end
    end
  end)
end

# Every field a policy declares `sensitive`, with the rule it names. Not an
# `api_field`, which pages show by rules of their own. Secrets
# aren't guarded here: models read them for their own methods, so a read in a
# view doesn't mean it's shown.
Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/policies"))
ApplicationPolicy.descendants.each do |policy|
  inherited = policy.superclass.field_rules
  own = policy.field_rules.reject { |field, rule| inherited[field] == rule || rule.in?(%i[public secret]) || policy.api_fields.include?(field) }

  own.group_by(&:last).each do |rule, fields|
    SensitiveFields.guard(policy, *fields.map(&:first), visible_if: rule)
  end
end

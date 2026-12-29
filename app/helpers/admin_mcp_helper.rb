# frozen_string_literal: true

module AdminMcpHelper
  ACTION_LABELS = {
    "add_event_tag"          => "Tag an organization",
    "remove_event_tag"       => "Remove organization tag",
    "add_transaction_tag"    => "Tag a transaction",
    "remove_transaction_tag" => "Remove transaction tag",
    "reveal_sensitive"       => "Reveal sensitive fields",
    "create_organization"    => "Create an organization",
    "create_disbursement"    => "Create org-to-org transfer",
    "approve_disbursement"   => "Approve org-to-org transfer",
    "reject_disbursement"    => "Reject org-to-org transfer",
    "approve_ach_transfer"   => "Approve outbound ACH transfer",
    "toggle_event_freeze"    => "Freeze or unfreeze organization",
    "add_comment"            => "Post a comment"
  }.freeze

  ACTION_CATEGORY_LABELS = {
    "organization_tagging" => "Organization tagging",
    "transaction_tagging"  => "Transaction tagging",
    "money_movement"       => "Money movement",
    "organizations"        => "Organizations",
    "communications"       => "Comments & notifications",
    "sensitive_data"       => "Sensitive data access"
  }.freeze

  def admin_mcp_caret
    inline_icon "down-caret", size: 20, class: "muted shrink-0 transition-transform"
  end

  def admin_mcp_tool_label(tool)
    {
      "discover"      => "Check available actions",
      "run"           => "Work on a request",
      "check_request" => "Check a decision",
      "report_gap"    => "Report a missing feature"
    }.fetch(tool, tool.to_s.humanize)
  end

  def admin_mcp_action_label(action_name)
    ACTION_LABELS.fetch(action_name.to_s, action_name.to_s.humanize)
  end

  def admin_mcp_category_label(category)
    ACTION_CATEGORY_LABELS.fetch(category.to_s, category.to_s.humanize)
  end

  # Renders the same colored AI-client icon badge used in Connected Apps.
  def admin_mcp_client_icon(connection, size: 28)
    client = connection&.client_info
    icon = client&.icon.presence || "agents/mcp"
    bg = client&.color.presence || "#3c4858"
    icon_size = (size * 0.64).round

    content_tag(:span,
                inline_icon(icon, size: icon_size),
                class: "inline-flex flex-shrink-0 items-center justify-center rounded-md text-white",
                style: "width: #{size}px; height: #{size}px; background: #{bg};")
  end

  # Avoids repeating "Claude (Claude)" when connection.name matches client_info.name.
  def admin_mcp_agent_attribution(connection)
    client = connection.client_info
    return connection.name if client.nil? || client.unknown?

    extras = []
    extras << client.name if client.name.casecmp?(connection.name) == false
    extras << "local app" if client.local?
    extras.any? ? "#{connection.name} (#{extras.join(', ')})" : connection.name
  end

  def admin_mcp_risk_badge(risk_level)
    case risk_level.to_s
    when "high" then admin_status_badge("High risk", "error")
    when "elevated" then admin_status_badge("Elevated risk", "pending")
    else admin_status_badge("Routine", "muted")
    end
  end

  def admin_mcp_status(item)
    return "Expired" if item.pending? && item.expired?
    return "Assistant inactive" if item.pending? && !item.connection.active?
    return "Waiting for review" if item.pending?
    return "Partly completed" if item.status == "partially_failed"

    item.status.humanize
  end

  def admin_mcp_step_title(step, snapshot)
    params = step["params"] || {}
    case step["action"]
    when "approve_disbursement", "reject_disbursement", "create_disbursement", "approve_ach_transfer"
      amount = snapshot["amount_cents"] || params["amount_cents"]
      return admin_mcp_action_label(step["action"]) unless amount

      verb = step["action"].split("_").first.capitalize
      kind = step["action"] == "approve_ach_transfer" ? "bank transfer" : "transfer"
      "#{verb} #{render_money(amount)} #{kind}"
    when "toggle_event_freeze"
      ActiveModel::Type::Boolean.new.cast(params["freeze"]) ? "Freeze organization funds" : "Unfreeze organization funds"
    when "add_comment"
      ActiveModel::Type::Boolean.new.cast(params["admin_only"]) ? "Post an admin-only comment" : "Share a comment with the organization"
    else
      admin_mcp_action_label(step["action"])
    end
  end

  def admin_mcp_request_headline(item)
    step = item.steps.first
    return item.summary_title unless step

    snapshot = step["before_snapshot"] || {}
    target = case step["action"]
             when /disbursement/
               %w[source destination].map { |side| snapshot["#{side}_event_name"] || snapshot["#{side}_event"] }.compact.join(" → ")
             when "approve_ach_transfer" then snapshot["recipient_name"]
             when "create_organization" then step.dig("params", "name")
             else snapshot["name"]
             end
    label = [admin_mcp_step_title(step, snapshot), target.presence].compact.join(" · ")
    item.steps.size > 1 ? "#{label} + #{item.steps.size - 1} more" : label
  end

  def admin_mcp_insufficient_funds?(step, snapshot)
    available = snapshot["source_available_balance_cents"]
    amount = snapshot["amount_cents"]
    step["action"] == "approve_disbursement" && available && amount && available < amount
  end

  def admin_mcp_change_value(field, value)
    return "Unavailable" if value.nil?
    return render_money(value) if field.end_with?("_cents")
    return value ? "Yes" : "No" if [true, false].include?(value)

    Array(value).join(", ").presence || "None"
  end

  def admin_mcp_risk_reason(reason)
    case reason
    when /Multi-step dependent/ then "This request combines a transfer with linked steps."
    when /money movement/i then "This request includes a transfer of #{reason[/\$[\d,.]+/]}."
    when /First time .*'([^']+)'/
      "New for this requester — #{admin_mcp_action_label(Regexp.last_match(1)).downcase}."
    when /Reveals sensitive data/ then "The assistant wants to see private information."
    else reason
    end
  end

  def admin_mcp_step_facts(step, live_snapshot, references: {})
    snap = (live_snapshot || {}).stringify_keys
    params = (step["params"] || {}).stringify_keys
    rows = []

    case step["action"].to_s
    when "approve_disbursement", "reject_disbursement", "create_disbursement"
      %w[source destination].each do |side|
        name = snap["#{side}_event_name"] || snap["#{side}_event"] || params["#{side}_event_id"]
        url = snap["#{side}_org_url"]
        if !url && name.to_s.start_with?("$")
          ref = name.split(".").first.delete_prefix("$")
          name = references[ref] || "Organization from a previous step"
        end
        rows << [side == "source" ? "From" : "To", name || "Unavailable", url]
      end
      available = snap["source_available_balance_cents"]
      balance = available || snap["source_balance_cents"]
      rows << [available ? "Available funds" : "Current balance", render_money(balance), nil] if balance
      rows << ["Transfer", "##{snap['disbursement_id']}", snap["hcb_url"]] if snap["disbursement_id"]
      rows << ["Status", snap["aasm_state"].humanize, nil] if snap["aasm_state"].present?
      rows << ["Requested by", snap["requester"], nil] if snap["requester"].present?
      rows << ["Memo", params["name"], nil] if params["name"].present?
      rows << ["Charge a fee", admin_boolean_badge(ActiveModel::Type::Boolean.new.cast(params["should_charge_fee"])), nil] if step["action"] == "create_disbursement"
      rows << ["Rejection note", params["rejection_note"], nil] if params["rejection_note"].present?
    when "approve_ach_transfer"
      rows << ["ACH transfer", "##{snap['ach_transfer_id']}", snap["hcb_url"]] if snap["ach_transfer_id"]
      rows << ["Bank", snap["bank_name"], nil] if snap["bank_name"].present?
      rows << ["Recipient", snap["recipient_name"], nil] if snap["recipient_name"].present?
      rows << ["Organization", snap["event"], nil] if snap["event"].present?
      rows << ["Current state", admin_status_badge(snap["aasm_state"]), nil] if snap["aasm_state"].present?
    when "add_event_tag", "remove_event_tag", "toggle_event_freeze"
      if snap["name"].present?
        org_val = snap["hcb_url"] ? link_to(snap["name"], snap["hcb_url"], target: "_blank", rel: "noopener") : snap["name"]
        rows << ["Organization", org_val, nil]
      end
      rows << ["Tag", tag.span(params["tag_name"], class: "badge bg-info ml-0"), nil] if params["tag_name"].present?
      rows << ["Current tags", Array(snap["event_tags"]).presence&.join(", ") || tag.span("None", class: "muted"), nil] if snap.key?("event_tags")
      rows << ["Available balance", render_money(snap["available_balance_cents"].to_i), nil] unless snap["available_balance_cents"].nil?
      rows << ["Financially frozen", admin_boolean_badge(snap["financially_frozen"]), nil] if snap.key?("financially_frozen")
    when "add_comment"
      target_label = "#{snap['target_resource'].to_s.singularize.humanize} ##{snap['target_id']}"
      target_val = snap["hcb_url"] ? link_to(target_label, snap["hcb_url"], target: "_blank", rel: "noopener") : target_label
      rows << ["Post on", target_val, nil]
      rows << ["Comment text", params["content"], nil] if params["content"].present?
    when "create_organization"
      rows << ["Organization", params["name"], nil]
      rows << ["Web address", snap["slug"], nil]
      rows << ["Address already in use", admin_boolean_badge(snap["address_taken"]), nil]
      rows << ["Description", params["description"], nil] if params["description"].present?
      rows << ["Public", admin_boolean_badge(ActiveModel::Type::Boolean.new.cast(params["is_public"])), nil]
      rows << ["Demo account", admin_boolean_badge(ActiveModel::Type::Boolean.new.cast(params["demo_mode"])), nil]
    when "add_transaction_tag", "remove_transaction_tag"
      rows << ["Transaction", "##{params['ledger_item_id']}", snap["hcb_url"]]
      rows << ["Amount", render_money(snap["amount_cents"]), nil] if snap["amount_cents"]
      rows << ["Currently tagged", admin_boolean_badge(snap["attached"]), nil] if snap.key?("attached")
      rows << ["Tag", snap["tag_label"] || step.dig("result", "tag_label") || "##{params['tag_id']}", nil]
    when "reveal_sensitive"
      target_label = "#{snap['resource'].to_s.singularize.humanize} ##{snap['record_id']}"
      target_val = snap["hcb_url"] ? link_to(target_label, snap["hcb_url"], target: "_blank", rel: "noopener") : target_label
      rows << ["Target record", target_val, nil]
      rows << ["Fields requested", Array(params["fields"]).map { |f| f.to_s.humanize }.join(", "), nil]
      rows << ["Grant duration", "15 minutes", nil]
    else
      params.each do |k, v|
        rows << [k.humanize, v.to_s, nil]
      end
    end

    rows
  end
end

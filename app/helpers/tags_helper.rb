# frozen_string_literal: true

module TagsHelper
  def ledger_tag_menu_allowed?(item, owner:)
    return false unless owner

    permissions = @ledger_tag_menu_permissions ||= {}
    permissions.fetch(owner) { permissions[owner] = policy(item).toggle_tag? }
  end

  def tag_dom_id(ledger_item, tag, suffix = "")
    "ledger_item_#{ledger_item.hashid}_tag_#{tag.hashid}#{suffix}"
  end

  def tag_dom_class(*args)
    ".#{tag_dom_id(*args)}"
  end
end

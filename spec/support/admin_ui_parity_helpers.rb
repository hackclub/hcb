# frozen_string_literal: true

# Helpers for the admin form specs (spec/controllers/admin/*_spec.rb).
#
# Those specs pin the contract between admin screens and AdminController:
# which endpoints each screen submits to, with which param names, which filters
# stick, which destructive actions confirm, and which pages the nav reaches.
#
# If one of them fails because you meant to change a form, update the
# expectation, but make sure the controller still reads the new params.
module AdminUiParityHelpers
  def page
    Nokogiri::HTML(response.body)
  end

  # Every form on the page as `[method, action, [field names]]`, ignoring
  # Rails plumbing (CSRF token, `_method`, submit button names) and the
  # layout's own forms (logout, "pretend I'm not an admin").
  def form_contracts
    page.css("form").filter_map do |form|
      action = form["action"].to_s
      next if action.start_with?("/users/")

      method = (form.at_css("input[name=_method]")&.[]("value") || form["method"] || "get").downcase
      names = form.css("input, select, textarea").filter_map do |input|
        name = input["name"]
        next if name.blank? || name.in?(%w[authenticity_token _method commit button])
        next if input["disabled"] && input["type"] == "hidden"

        name
      end
      contract = [method, action, names.uniq.sort]

      # A submit button with `formaction` posts the same fields somewhere else.
      redirects = form.css("button[formaction], input[formaction]").map do |button|
        [(button["formmethod"] || method).downcase, button["formaction"], names.uniq.sort]
      end

      [contract, *redirects]
    end.flatten(1)
  end

  def form_fields(method, action)
    matches = form_contracts.select { |m, a, _| m == method && a == action }
    expect(matches).not_to be_empty, "expected a #{method.upcase} form to #{action}, got: #{form_contracts.map { |m, a, _| "#{m.upcase} #{a}" }.inspect}"
    matches.flat_map(&:last).uniq.sort
  end

  # Runs the request in the block for `user` without the sidebar flag, then
  # with it, and returns what `contract` collects from each page as
  # `[without, with]`. Both must render, the second inside the admin shell.
  def contracts_in_both_layouts(user, contract: -> { form_contracts })
    Flipper.disable(Admin::SidebarLayout::FLAG)
    yield
    expect(response).to have_http_status(:ok)
    before = contract.call

    Flipper.enable(Admin::SidebarLayout::FLAG, user)
    yield
    expect(response).to have_http_status(:ok)
    expect(page.at_css("main.admin-app")).to be_present

    [before, contract.call]
  end

  # The layout titles the page with an h2; a screen must not add its own h1.
  def expect_one_page_heading(text)
    headings = page.css("#main h1, #main h2").map { |h| h.text.squish }
    expect(headings).to include(text)
    expect(page.css("#main h1")).to be_empty
  end

  def filter_form(action)
    page.css("form").find { |f| f["action"] == action && f["method"].to_s.downcase == "get" } ||
      raise("no GET filter form for #{action}")
  end
end

# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Continuing an application from an agent link", type: :system do
  let(:user) { create(:user, verified: true) }

  before { stub_intl_tel_input }

  def open_link(**fields)
    visit "#{prefill_applications_path}##{URI.encode_www_form(fields)}"
    expect(page).to have_text("Review your project.")
    expect(URI(page.current_url).fragment).to be_nil
  end

  it "offers the prompt before sign-in and carries the project through email verification" do
    # The email code page loads a fingerprinting module from a third-party CDN.
    page.driver.browser.page.command("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
      window.addEventListener("unhandledrejection", event => {
        if (event.reason?.message?.includes("cdn.jsdelivr.net/npm/@fingerprintjs/")) event.preventDefault()
      })
    JS
    visit new_application_path
    click_button "Draft with AI"
    prompt = find("textarea[aria-label='Application prompt']").value
    expect(prompt).to include(apply_llms_path, "clickable link")
    expect(prompt).not_to include("draft=")

    visit "#{prefill_applications_path}#teen_led=true&name=Robots+%26+Friends&description=Free+workshops&political_description=Lobbying"
    expect(page).to have_field("Project name", with: "Robots & Friends")
    expect(page).to have_field("Tell us about your project", with: "Free workshops")
    expect(page).to have_no_field("Email address")
    expect(page.current_url).not_to include("Robots")
    expect(User.find_by(email: "applicant@example.org")).to be_nil
    fill_in "Project name", with: "Robotics Club"
    select "No", from: "Is your project involved with political activity?"
    select "Yes", from: "Have you applied for fiscal sponsorship with HCB in the past?"
    click_button "Sign in to save"
    expect(page).to have_field("Email address")
    expect(find("input[name='login[return_to]']", visible: :hidden).value).not_to include("Robots")
    fill_in "Email address", with: "applicant@example.org"
    click_button "Continue"
    expect(page).to have_field("login_code")
    applicant = User.find_by!(email: "applicant@example.org")
    fill_in "login_code", with: ActionMailer::Base.deliveries.last.subject[/\d{3}-\d{3}/].delete("-")
    click_button "Continue"

    expect(page).to have_text("Tell us about yourself.")
    expect(evaluate_script("Object.keys(sessionStorage).filter(key => key.startsWith('hcb-application:'))")).to be_empty
    expect(applicant.applications.reload.sole).to have_attributes(name: "Robotics Club", teen_led: true, aasm_state: "draft",
                                                                  description: "Free workshops", political_description: nil, previously_applied: true, ai_assisted: true)
  end

  it "asks for a missing age group and keeps the answers from an older query-string link" do
    sign_in(user)
    visit prefill_applications_path(name: "Community lab", description: "Weekend science", email: "ignored@example.org")
    expect(page).to have_text("How old are you?")
    choose "18 or under", allow_label_click: true
    click_button "Review answers"
    expect(page).to have_field("Project name", with: "Community lab")
    expect(page).to have_field("Tell us about your project", with: "Weekend science")
    expect(URI(page.current_url).query).to be_nil
  end

  it "lets applicants correct their age group without saving the suggested answers" do
    open_link(teen_led: true, name: "Community lab")
    click_button "Change age group"
    expect(page).to have_field("Annual budget")
    expect(page).to have_field("Project name", with: "Community lab")
    expect(Event::Application.count).to eq(0)
  end

  it "previews the agent's edits without saving them and continues the same draft" do
    sign_in(user)
    application = create(:event_application, user:, teen_led: false, name: "Existing project", description: "First draft")
    description = (["We run free science workshops for students."] * 8).join(" ")
    open_link(draft: application.to_param, description:, website_url: "https://example.org/?a=1&b=2",
              planning_duration: "4 months", team_size: 5, annual_budget: "65000", committed_amount: "4500.25",
              funding_source: "Community Fund", teen_led: true, full_name: "Ignored", address_city: "Ignored")

    expect(page).to have_field("Project name", with: application.name)
    expect(page).to have_field("website_url_field", with: "https://example.org/?a=1&b=2")
    expect(page).to have_field("Annual budget", with: "65000.00")
    expect(page).to have_field("What is the source of your funding?", with: "Community Fund")
    expect(page).to have_no_text("more words required")
    expect(application.reload).to have_attributes(description: "First draft", ai_assisted: false)

    fill_in "Team size", with: 7
    click_button "Save and continue"
    expect(page).to have_current_path(personal_info_application_path(application))
    expect(user.applications.reload.sole).to have_attributes(description:, team_size: 7, ai_assisted: true,
                                                             committed_amount_cents: 4500_25, teen_led: false, address_city: nil)
    expect(user.reload.full_name).not_to eq("Ignored")
  end

  it "requires sign-in before loading a saved draft" do
    draft = create(:event_application, user:, name: "Private project", description: "Original", teen_led: true)
    visit "#{prefill_applications_path}#draft=#{draft.to_param}&description=Updated"
    expect(page).to have_field("Email address")
    expect(page).to have_no_text("Private project")
    resume_path = find("input[name='login[return_to]']", visible: :hidden).value
    sign_in(user)
    visit resume_path
    expect(page).to have_field("Project name", with: "Private project")
    expect(page).to have_field("Tell us about your project", with: "Updated")
    expect(draft.reload).to have_attributes(description: "Original", ai_assisted: false)
  end

  it "never saves answers from a link pretending to resume a sign-in" do
    sign_in(user)
    visit "#{prefill_applications_path}?resume=missing#name=Example&teen_led=true"
    expect(page).to have_text("We couldn’t open")
    expect(user.applications).to be_empty
  end

  it "marks assisted applications in the ops list and detail view" do
    sign_in(create(:user, :make_admin))
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
    assisted = create(:event_application, name: "Robotics Club", ai_assisted: true)
    create(:event_application, name: "Art Club")

    visit applications_admin_index_path
    expect(find("tr", text: "Robotics Club")).to have_text("AI-assisted")
    expect(find("tr", text: "Art Club")).to have_no_text("AI-assisted")
    visit submission_application_path(assisted)
    expect(page).to have_text("AI-assisted")
  end

  it "keeps the ops badge off the applicant’s submission" do
    sign_in(user)
    application = create(:event_application, user:, ai_assisted: true, aasm_state: "submitted")
    visit submission_application_path(application)
    expect(page).to have_text("Your application for")
    expect(page).to have_no_text("AI-assisted")
  end
end

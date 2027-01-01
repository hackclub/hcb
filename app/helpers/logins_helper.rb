# frozen_string_literal: true

module LoginsHelper
  # Keep the subject in view when a wide photo is cropped to the desktop panel.
  LOGIN_PROJECTS = [
    { slug: "reboot", caption: "Kernel magazine by Reboot", image: "applications/projects/reboot.webp" },
    { slug: "green-mountain-robotics", caption: "Green Mountain Robotics", image: "applications/projects/green-mountain-robotics.webp" },
    { slug: "ai-security-forum", caption: "AI Security Forum", image: "logins/ai-security-forum.webp", position: "93%" },
    { slug: "the-charlotte-bridge", caption: "The Charlotte Bridge", image: "logins/the-charlotte-bridge.webp", position: "58%" },
    { slug: "assemble", caption: "Assemble, Summer 2022", image: "logins/assemble.webp" }
  ].freeze

  def login_project
    # Keep the same project through verification, retries and method changes.
    LOGIN_PROJECTS.find { |project| project[:slug] == session[:login_project] } ||
      LOGIN_PROJECTS.sample.tap { |project| session[:login_project] = project[:slug] }
  end

end

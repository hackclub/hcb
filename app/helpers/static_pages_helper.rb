# frozen_string_literal: true

module StaticPagesHelper
  def flavor_text
    FlavorTextService.new(user: current_user).generate
  end

  def render_permissions(permissions, depth = 0)
    colspan = OrganizerPosition.roles.size + 1

    capture do
      permissions.each_with_index do |(k, v), i|

        # Nested title (for feature groups)
        if v.is_a?(Hash)
          concat(content_tag(:tr) do
            content_tag(:th, colspan:, class: "h#{depth + 2} whitespace-normal #{"pt3" unless i.zero?}", style: "--perm-depth: #{depth}") do
              concat k

              if v[:_preface]
                concat content_tag(:span, v[:_preface], class: "muted regular block mt-0.5 sm:inline sm:pl-4 h5")
              end
            end
          end)

          concat render_permissions(v, depth + 1)

        # Row for feature with permission icons
        elsif v.is_a?(Symbol)
          concat(content_tag(:tr) do
            concat content_tag(:th, k, class: "regular whitespace-normal", style: "--perm-depth: #{depth}")

            needed_role_num = OrganizerPosition.roles[v]

            OrganizerPosition.roles.each_value do |role_num|
              if role_num >= needed_role_num
                concat content_tag(:td, "✅", class: "text-center")
              else
                concat content_tag(:td, "❌", class: "text-center")
              end
            end
          end)
        end

      end
    end
  end
end

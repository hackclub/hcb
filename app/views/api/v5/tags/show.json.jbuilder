# frozen_string_literal: true

json.partial! "api/v5/tags/tag", tag: @tag
v5_permissions json, @tag

# frozen_string_literal: true

json.partial! "api/v5/exports/export", export: @export
v5_permissions json, @export

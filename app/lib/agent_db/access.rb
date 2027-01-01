# frozen_string_literal: true

module AgentDb
  # Which organizations a person can read, and as what, worked out from HCB's
  # database at the moment they ask. Nothing about who can see what is kept
  # in the agents database between queries, so removing someone from an
  # organization takes effect on their agent's next query.
  module Access
    # Long enough for one query, with room for a slow one.
    TTL = 60.seconds

    module_function

    # { organization id => level }, where level is ORG_ROLES' number. The
    # same answer as Authz::Membership for every organization at once:
    #
    #   reader   any position on the organization or an ancestor
    #   member   a member or manager position on it, or manager on an ancestor
    #   manager  a manager position on it or an ancestor
    #
    # spec/agent_db/access_spec.rb holds the two to each other.
    def levels_for(user)
      roles = OrganizerPosition.roles
      sql = ActiveRecord::Base.sanitize_sql([<<~SQL, { user_id: user.id, manager: roles.fetch("manager"), member: roles.fetch("member") }])
        WITH RECURSIVE tree AS (
          SELECT event_id AS id,
                 CASE WHEN role >= :manager THEN 3 WHEN role >= :member THEN 2 ELSE 1 END AS level,
                 0 AS depth
          FROM organizer_positions
          WHERE user_id = :user_id AND deleted_at IS NULL
          UNION ALL
          SELECT events.id, CASE WHEN tree.level = 3 THEN 3 ELSE 1 END, tree.depth + 1
          FROM events JOIN tree ON events.parent_id = tree.id
          WHERE tree.depth < 50
        )
        SELECT id, MAX(level) FROM tree GROUP BY id
      SQL

      ActiveRecord::Base.connection.select_rows(sql).to_h { |id, level| [id.to_i, level.to_i] }
    end

    # Writes the person's organizations where only this one query can use
    # them, and returns the token that finds them. The token is random and
    # short-lived, so a query can't name anyone else's.
    def grant(user)
      token = SecureRandom.uuid
      levels = levels_for(user)

      Connection.loader do |db|
        db.transaction do
          db.execute("INSERT INTO #{META_SCHEMA}.access_sessions (token, user_id, expires_at) VALUES (#{db.quote(token)}, #{user.id.to_i}, now() + interval '#{TTL.to_i} seconds')")
          levels.each_slice(1_000) do |slice|
            values = slice.map { |id, level| "(#{db.quote(token)}, #{id.to_i}, #{level.to_i})" }.join(", ")
            db.execute("INSERT INTO #{META_SCHEMA}.access_grants (token, organization_id, role) VALUES #{values}")
          end
        end
      end

      token
    end

    def revoke(token)
      Connection.loader { |db| db.execute("DELETE FROM #{META_SCHEMA}.access_sessions WHERE token = #{db.quote(token)} OR expires_at < now()") }
    end
  end
end

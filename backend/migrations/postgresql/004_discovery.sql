CREATE VIEW profile_details AS
    SELECT p.*, a.birth_date, a.email, a.is_demo, a.email_verified_at, f.id AS photo_id
    FROM profiles p
    JOIN accounts a ON a.id = p.user_id
    LEFT JOIN photos f ON f.owner_id = p.user_id;

CREATE INDEX profiles_interests ON profiles USING gin(interests);

CREATE FUNCTION pair_blocked(first_id bigint, second_id bigint)
RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM blocks
        WHERE (actor = first_id AND target = second_id)
           OR (actor = second_id AND target = first_id)
    )
$$;

-- An existing NORMAL match takes precedence over the BLIND privacy window.
CREATE FUNCTION blind_guarded(first_id bigint, second_id bigint, at_time bigint)
RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT NOT EXISTS (
        SELECT 1 FROM chats
        WHERE low_user = least(first_id, second_id) AND high_user = greatest(first_id, second_id)
          AND mode = 'NORMAL'
    ) AND (
        EXISTS (
            SELECT 1 FROM chats
            WHERE low_user = least(first_id, second_id) AND high_user = greatest(first_id, second_id)
              AND mode = 'BLIND' AND closed_at IS NULL
        ) OR EXISTS (
            SELECT 1 FROM blind_pair_guards
            WHERE low_user = least(first_id, second_id) AND high_user = greatest(first_id, second_id)
              AND expires_at > at_time
        )
    )
$$;

UPDATE versions SET version = '4.5.0' WHERE component = 'schema';

-- Restricted scope of a token, NULL for a regular user token (#6153).
-- The check keeps the script idempotent; it does not use ADD COLUMN IF NOT
-- EXISTS so that it also works on PostgreSQL < 9.6.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_schema = current_schema()
                     AND table_name = 'user_tokens' AND column_name = 'scope') THEN
        ALTER TABLE user_tokens ADD COLUMN scope VARCHAR(32);
    END IF;
END
$$;

-- Scoped tokens are not regular user tokens, remove them before dropping
-- the column so that they do not become valid for everything. The check
-- keeps the script idempotent when the column is already gone.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = current_schema()
                 AND table_name = 'user_tokens' AND column_name = 'scope') THEN
        DELETE FROM user_tokens WHERE scope IS NOT NULL;
    END IF;
END
$$;
ALTER TABLE user_tokens DROP COLUMN IF EXISTS scope;

UPDATE versions SET version = '4.3.0' WHERE component = 'schema';

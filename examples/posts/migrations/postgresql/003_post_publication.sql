-- A non-empty legacy table has no ownership information and must be exported first.
ALTER TABLE posts ADD COLUMN author_id INTEGER NOT NULL REFERENCES authors(id);
ALTER TABLE posts ADD COLUMN published INTEGER NOT NULL DEFAULT 0 CHECK (published IN (0, 1));
CREATE INDEX posts_author ON posts(author_id, id);

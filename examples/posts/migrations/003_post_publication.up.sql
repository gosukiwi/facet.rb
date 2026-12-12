CREATE TABLE owned_posts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  author_id INTEGER NOT NULL REFERENCES authors(id),
  published INTEGER NOT NULL DEFAULT 0 CHECK (published IN (0, 1))
);

-- Legacy rows have no author. Fail if any exist, leaving the old table intact.
INSERT INTO owned_posts (id, title, body) SELECT id, title, body FROM posts;
DROP TABLE posts;
ALTER TABLE owned_posts RENAME TO posts;

CREATE INDEX posts_author ON posts(author_id, id);

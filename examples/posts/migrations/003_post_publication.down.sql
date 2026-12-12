DROP INDEX IF EXISTS posts_author;

CREATE TABLE legacy_posts (
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  body TEXT NOT NULL
);

INSERT INTO legacy_posts (id, title, body) SELECT id, title, body FROM posts;
DROP TABLE posts;
ALTER TABLE legacy_posts RENAME TO posts;

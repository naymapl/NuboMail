/// The database format, one step per version. NuboMail opens databases made by every earlier release,
/// so a step is never changed once released; new ones go at the end.
let schemaSteps: [String] = [
	// 1
	"""
	CREATE TABLE accounts (
		id TEXT PRIMARY KEY,
		email TEXT NOT NULL,
		display_name TEXT NOT NULL DEFAULT '',
		server_url TEXT NOT NULL,
		session_url TEXT NOT NULL,
		api_url TEXT NOT NULL,
		download_url TEXT NOT NULL,
		jmap_account_id TEXT NOT NULL,
		created_at INTEGER NOT NULL
	);

	CREATE TABLE mailboxes (
		account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
		id TEXT NOT NULL,
		name TEXT NOT NULL,
		parent_id TEXT,
		role TEXT,
		sort_order INTEGER NOT NULL DEFAULT 0,
		total_emails INTEGER NOT NULL DEFAULT 0,
		unread_emails INTEGER NOT NULL DEFAULT 0,
		PRIMARY KEY (account_id, id)
	);

	CREATE TABLE messages (
		pk INTEGER PRIMARY KEY,
		account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
		id TEXT NOT NULL,
		thread_id TEXT NOT NULL,
		mailbox_id TEXT NOT NULL,
		from_name TEXT NOT NULL DEFAULT '',
		from_email TEXT NOT NULL DEFAULT '',
		subject TEXT NOT NULL DEFAULT '',
		preview TEXT NOT NULL DEFAULT '',
		received_at INTEGER NOT NULL,
		seen INTEGER NOT NULL DEFAULT 0,
		flagged INTEGER NOT NULL DEFAULT 0,
		has_attachment INTEGER NOT NULL DEFAULT 0,
		size INTEGER NOT NULL DEFAULT 0,
		UNIQUE (account_id, id)
	);
	CREATE INDEX messages_by_mailbox ON messages (account_id, mailbox_id, received_at DESC);
	CREATE INDEX messages_by_flag ON messages (account_id, flagged, received_at DESC);

	CREATE TABLE bodies (
		account_id TEXT NOT NULL,
		id TEXT NOT NULL,
		html TEXT NOT NULL,
		has_remote_content INTEGER NOT NULL DEFAULT 0,
		to_json TEXT NOT NULL DEFAULT '[]',
		cc_json TEXT NOT NULL DEFAULT '[]',
		reply_to_json TEXT NOT NULL DEFAULT '[]',
		attachments_json TEXT NOT NULL DEFAULT '[]',
		fetched_at INTEGER NOT NULL,
		PRIMARY KEY (account_id, id),
		FOREIGN KEY (account_id, id) REFERENCES messages (account_id, id) ON DELETE CASCADE
	);

	CREATE TABLE actions (
		seq INTEGER PRIMARY KEY,
		client_id TEXT NOT NULL UNIQUE,
		account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
		kind TEXT NOT NULL,
		payload TEXT NOT NULL,
		attempts INTEGER NOT NULL DEFAULT 0,
		last_error TEXT,
		created_at INTEGER NOT NULL
	);

	CREATE VIRTUAL TABLE messages_fts USING fts5 (
		subject, from_name, from_email, preview,
		content = 'messages', content_rowid = 'pk',
		tokenize = 'unicode61 remove_diacritics 2'
	);
	CREATE TRIGGER messages_fts_insert AFTER INSERT ON messages BEGIN
		INSERT INTO messages_fts (rowid, subject, from_name, from_email, preview)
		VALUES (new.pk, new.subject, new.from_name, new.from_email, new.preview);
	END;
	CREATE TRIGGER messages_fts_delete AFTER DELETE ON messages BEGIN
		INSERT INTO messages_fts (messages_fts, rowid, subject, from_name, from_email, preview)
		VALUES ('delete', old.pk, old.subject, old.from_name, old.from_email, old.preview);
	END;
	CREATE TRIGGER messages_fts_update AFTER UPDATE OF subject, from_name, from_email, preview ON messages BEGIN
		INSERT INTO messages_fts (messages_fts, rowid, subject, from_name, from_email, preview)
		VALUES ('delete', old.pk, old.subject, old.from_name, old.from_email, old.preview);
		INSERT INTO messages_fts (rowid, subject, from_name, from_email, preview)
		VALUES (new.pk, new.subject, new.from_name, new.from_email, new.preview);
	END;
	""",
	// 2
	"""
	ALTER TABLE accounts ADD COLUMN upload_url TEXT NOT NULL DEFAULT '';
	ALTER TABLE bodies ADD COLUMN message_id TEXT;
	ALTER TABLE bodies ADD COLUMN references_json TEXT NOT NULL DEFAULT '[]';
	ALTER TABLE actions ADD COLUMN summary TEXT NOT NULL DEFAULT '';

	CREATE TABLE identities (
		account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
		id TEXT NOT NULL,
		name TEXT NOT NULL DEFAULT '',
		email TEXT NOT NULL,
		PRIMARY KEY (account_id, id)
	);
	""",
	// 3
	"""
	ALTER TABLE messages ADD COLUMN to_display TEXT NOT NULL DEFAULT '';
	""",
	// 4
	"""
	ALTER TABLE accounts ADD COLUMN email_state TEXT;
	ALTER TABLE accounts ADD COLUMN auth_kind TEXT NOT NULL DEFAULT 'app_password';
	""",
	// 5
	"""
	ALTER TABLE accounts ADD COLUMN protocol TEXT NOT NULL DEFAULT 'jmap';
	ALTER TABLE accounts ADD COLUMN mail_config TEXT;
	""",
	// 6
	"""
	DELETE FROM bodies;
	""",
	// 7
	"""
	CREATE TABLE summaries (
		account_id TEXT NOT NULL,
		id TEXT NOT NULL,
		text TEXT NOT NULL,
		created_at INTEGER NOT NULL,
		PRIMARY KEY (account_id, id),
		FOREIGN KEY (account_id, id) REFERENCES messages (account_id, id) ON DELETE CASCADE
	);
	""",
	// 8
	"""
	CREATE VIRTUAL TABLE bodies_fts USING fts5 (
		text,
		tokenize = 'unicode61 remove_diacritics 2',
		prefix = '2 3'
	);
	CREATE TRIGGER bodies_fts_message_delete AFTER DELETE ON messages BEGIN
		DELETE FROM bodies_fts WHERE rowid = old.pk;
	END;
	CREATE TRIGGER bodies_fts_body_delete AFTER DELETE ON bodies BEGIN
		DELETE FROM bodies_fts WHERE rowid = (SELECT pk FROM messages WHERE account_id = old.account_id AND id = old.id);
	END;
	""",
	// 9: bodies with attachments are read again. Their attachments are numbered by the message parser,
	// and this release has its own.
	"""
	DELETE FROM bodies WHERE attachments_json != '[]';
	""",
]

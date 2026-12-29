import Testing

@testable import BetterGitCore

struct SemanticSQLTests {
    private let path = "drizzle/0010_migration.sql"

    @Test func multipleActionsAndQuotedNames() throws {
        let sql = """
            ALTER TABLE ONLY "public"."users"
                ADD COLUMN IF NOT EXISTS "cost" decimal(12, 2) DEFAULT round(1.1, 2),
                DROP COLUMN IF EXISTS "history" CASCADE,
                ALTER COLUMN "id" SET DATA TYPE bigint
                    USING "id"::bigint,
                ALTER COLUMN note DROP DEFAULT,
                DROP CONSTRAINT "old_key";
            """
        let report = try #require(SemanticSQL.analyze(SemanticInput(path, after: sql)))
        #expect(report.kind == .schema)
        #expect(!report.partial)
        #expect(report.items.count == 5)
        let critical = report.items.filter { $0.level == .critical }
        #expect(critical.map(\.title) == ["history", "id"])
        #expect(critical.map(\.action) == [.removed, .changed])
        #expect(critical[0].group == "public.users")
        #expect(critical[0].location == SemanticLocation(path, .right, 3))
        #expect(critical[1].location == SemanticLocation(path, .right, 4, endLine: 5))
        #expect(critical[1].after?.contains("bigint") == true)
        #expect(report.items.contains { $0.title == "note" && $0.action == .changed })
    }

    @Test func editedDeclarationsAndConstraints() throws {
        let before = """
            CREATE TABLE user_log (
                cost numeric(10, 2) NOT NULL,
                retired timestamp with time zone,
                status text DEFAULT 'a,b',
                CONSTRAINT cost_ok CHECK (cost > 0)
            );
            """
        let after = """
            CREATE TABLE user_log (
                cost numeric(12, 2) NOT NULL,
                status text DEFAULT 'b,a',
                born timestamp with time zone,
                CONSTRAINT cost_ok CHECK (cost >= 0)
            );
            """
        let items = try #require(SemanticSQL.analyze(SemanticInput(path, before: before, after: after))?.items)
        #expect(items.count == 5)
        let cost = try #require(items.first { $0.title == "cost" })
        #expect(cost.action == .changed && cost.level == .critical)
        #expect(cost.before?.contains("10") == true && cost.after?.contains("12") == true)
        #expect(items.first { $0.title == "status" }?.level != .critical)
        #expect(items.first { $0.title == "born" }?.action == .added)
        #expect(items.first { $0.title == "cost_ok" }?.action == .changed)
        let retired = try #require(items.first { $0.title == "retired" })
        #expect(retired.location == SemanticLocation(path, .left, 3))
        #expect(retired.action == .removed && retired.level != .critical)
        #expect(!retired.detail.lowercased().contains("drop column"))
    }

    @Test func commentsLiteralsAndProcedureBodiesAreNotDDL() throws {
        let sql = """
            -- DROP TABLE secret;
            /* nested /* ; */ ALTER TABLE t DROP COLUMN no; */
            DO $code$ BEGIN ALTER TABLE t DROP COLUMN no; END; $code$;
            SELECT 'a;''; DROP TABLE fake;';
            CREATE FUNCTION f() RETURNS void AS $$ DROP TABLE bad; $$ LANGUAGE SQL;
            ALTER TABLE "t-name" ADD COLUMN "last, first" text DEFAULT 'a;)';
            DROP TABLE IF EXISTS app.sessions, logs RESTRICT;
            """
        let report = try #require(SemanticSQL.analyze(SemanticInput(path, after: sql)))
        #expect(report.partial)
        #expect(report.items.count == 3)
        #expect(report.items.first { $0.location?.line == 6 }?.action == .added)
        #expect(report.items.filter { $0.level == .critical }.count == 2)
        #expect(report.items.filter { $0.level == .critical }.allSatisfy { $0.location?.line == 7 })
    }

    @Test func removedOperationsAreNotReverseMigrations() throws {
        let old = "ALTER TABLE a DROP COLUMN ignored; DROP TABLE log;"
        let report = try #require(
            SemanticSQL.analyze(SemanticInput(path, before: old, after: "", oldPath: "previous.sql")))
        #expect(report.items.count == 2)
        #expect(report.items.allSatisfy { $0.location == SemanticLocation("previous.sql", .left, 1) })
        #expect(report.items.allSatisfy { $0.action == .removed && $0.level != .critical && $0.after == nil })
    }

    @Test func changedIndexesRenamesAndTypes() throws {
        let sql = """
            CREATE UNIQUE INDEX IF NOT EXISTS idx ON "users" USING btree (name, dob);
            ALTER TABLE users RENAME COLUMN name TO display_name;
            ALTER TABLE users MODIFY COLUMN dob DATETIME NOT NULL;
            DROP INDEX IF EXISTS old_users;
            """
        let report = try #require(SemanticSQL.analyze(SemanticInput(path, after: sql)))
        #expect(report.items.count == 4)
        #expect(report.items.contains { $0.title == "idx" && $0.group == "users" && $0.action == .added })
        #expect(report.items.contains { $0.action == .changed && $0.after == "display_name" })
        #expect(report.items.contains { $0.level != .normal && $0.title == "dob" })
        #expect(!report.items.contains { $0.level == .critical && $0.title == "old_users" })
    }

    @Test func avoidsStaleResultsAndFormattingNoise() {
        let before = "alter table t add column a text not null;"
        let after = "ALTER TABLE t /* comment */ ADD COLUMN a\r\n TEXT NOT NULL;"
        #expect(SemanticSQL.analyze(SemanticInput(path, before: before, after: after)) == nil)
        #expect(SemanticSQL.analyze(SemanticInput(path, after: "-- drop table a;")) == nil)
        #expect(SemanticSQL.analyze(SemanticInput(path, after: "UPDATE t SET x = 10;")) == nil)
        #expect(SemanticSQL.analyze(SemanticInput(path, after: "ALTER TABLE a DROP NOT NULL;")) == nil)
        #expect(SemanticSQL.analyze(SemanticInput(path, after: "SELECT 'oops; DROP TABLE log;")) == nil)
        #expect(SemanticSQL.analyze(SemanticInput(path, after: "ALTER TABLE t DROP COLUMN;")) == nil)
    }

    @Test func comparesRepeatedOperationsAndKeepsPreciseAnchors() throws {
        let before = """
            ALTER TABLE users ALTER id TYPE int;
            ALTER TABLE users ALTER id TYPE bigint;
            ALTER TABLE users DROP COLUMN old;
            """
        let after = """
            ALTER TABLE users ALTER id TYPE int;
            ALTER TABLE users ALTER id TYPE numeric(16, 0);
            ALTER TABLE users DROP COLUMN old CASCADE;
            """
        let items = try #require(SemanticSQL.analyze(SemanticInput(path, before: before, after: after))?.items)
        #expect(items.count == 2)
        let id = try #require(items.first)
        #expect(id.before == "bigint" && id.after == "numeric(16, 0)")
        #expect(id.location == SemanticLocation(path, .right, 2))
        #expect(id.related == [SemanticLocation(path, .left, 2)])
        #expect(items.last?.detail.contains("cascade") == true)
    }

    @Test func highlightsDropsFirstAndSeparatesRollbackSections() throws {
        let sql = """
            -- +goose Up
            CREATE TABLE log (name text, tags text[] DEFAULT ARRAY['a', 'b']);
            ALTER TABLE customer DROP COLUMN legacy;
            -- +goose Down
            ALTER TABLE customer ADD COLUMN legacy text;
            DROP TABLE log;
            """
        let report = try #require(SemanticSQL.analyze(SemanticInput(path, after: sql)))
        #expect(report.items.count == 6)
        #expect(report.items.first?.title == "legacy")
        #expect(report.items.prefix(2).allSatisfy { $0.level == .critical })
        #expect(report.items[1].group.contains("Rollback"))
        #expect(report.items[1].location == SemanticLocation(path, .right, 6))
        let down = try #require(
            SemanticSQL.analyze(SemanticInput("migrations/123.down.sql", after: "DROP TABLE users;")))
        #expect(down.items.first?.group.contains("Rollback") == true)
    }

    @Test func mysqlAndBracketQuotedIdentifiers() throws {
        let before = "ALTER TABLE `t` MODIFY COLUMN `value` int NOT NULL;"
        let after = """
            ALTER TABLE `t` MODIFY COLUMN `value` bigint NOT NULL;
            ALTER TABLE `t` CHANGE COLUMN old_name new_name text;
            ALTER TABLE [dbo].[events] DROP CONSTRAINT [fk_event];
            ALTER TABLE [dbo].[events] ALTER COLUMN [event type] VARCHAR(10);
            """
        let items = try #require(SemanticSQL.analyze(SemanticInput(path, before: before, after: after))?.items)
        #expect(items.count == 4)
        #expect(items.first?.title == "value" && items.first?.level == .critical)
        #expect(items.contains { $0.title == "old_name" && $0.after == "new_name text" })
        #expect(items.contains { $0.group == "dbo.events" && $0.title == "fk_event" && $0.level == .attention })
        #expect(items.contains { $0.title == "event type" && $0.after == "varchar(10)" })
    }

    @Test func refusesInlineDataAndUnknownStatementDelimiters() {
        let copy = "COPY data FROM stdin;\nDROP TABLE log;\n\\."
        #expect(SemanticSQL.analyze(SemanticInput(path, after: copy)) == nil)
        let routine = "DELIMITER //\nCREATE PROCEDURE p() BEGIN SELECT 1; DROP TABLE log; END//"
        #expect(SemanticSQL.analyze(SemanticInput(path, after: routine)) == nil)
        let broken = "ALTER TABLE a DROP COLUMN old; /* unclosed"
        #expect(SemanticSQL.analyze(SemanticInput(path, after: broken)) == nil)
    }

    @Test func indexesAndKeysAreNotColumns() throws {
        let sql = "ALTER TABLE users ADD INDEX idx_email (email), ADD KEY idx2 (name);"
        let report = try #require(SemanticSQL.analyze(SemanticInput(path, after: sql)))
        #expect(!report.partial)
        #expect(report.items.map(\.title) == ["idx_email", "idx2"])
        #expect(report.items.allSatisfy { $0.detail == "Create index" && $0.group == "users" })

        let variants = """
            CREATE TABLE users(id int, UNIQUE KEY idx_user (id), INDEX idx_other ((lower(name))));
            ALTER TABLE users DROP KEY idx_user, DROP INDEX idx_other, ADD COLUMN "key" text;
            ALTER TABLE profiles ADD COLUMN key varchar(30);
            """
        let rows = try #require(SemanticSQL.analyze(SemanticInput(path, after: variants))?.items)
        #expect(rows.filter { $0.detail == "Create index" }.count == 2)
        #expect(rows.filter { $0.detail == "Drop index" && $0.level == .attention }.count == 2)
        #expect(rows.filter { $0.detail == "Add column" }.map(\.title) == ["key", "key"])
    }

    @Test func tableOptionsNeverBecomePartOfAColumn() throws {
        let sql = "CREATE TABLE logs(id bigint, body text) PARTITION BY HASH (id);"
        let report = try #require(SemanticSQL.analyze(SemanticInput(path, after: sql)))
        #expect(report.partial)
        #expect(report.items.first { $0.title == "body" }?.after == "text")
        let nested = """
            CREATE TABLE logs(
                cost numeric(10, 2) DEFAULT round(1.1, 2),
                name varchar(200) CHECK (length(name) > 2)
            ) INHERITS (a, b);
            ALTER TABLE logs ADD PARTITION (PARTITION p VALUES LESS THAN (100));
            """
        let read = try #require(SemanticSQL.analyze(SemanticInput(path, after: nested)))
        #expect(read.partial)
        #expect(read.items.map(\.title) == ["logs", "cost", "name"])
        #expect(read.items.last?.location?.endLine == 3)
    }

    @Test func preservesPostgresCastsAndAvoidsRedundantRowText() throws {
        let sql = """
            CREATE TABLE logs (
                payload jsonb DEFAULT '{}'::jsonb NOT NULL,
                source text DEFAULT 'literal : : value'::text
            );
            ALTER TABLE users DROP COLUMN IF EXISTS is_active;
            ALTER TABLE users RENAME COLUMN nickname TO display_name;
            DROP INDEX old_key;
            DROP TABLE unused;
            """
        let rows = try #require(SemanticSQL.analyze(SemanticInput(path, after: sql))?.items)
        let payload = try #require(rows.first { $0.title == "payload" })
        #expect(payload.after == "jsonb default '{}'::jsonb not null")
        #expect(payload.detail.isEmpty)
        #expect(rows.first { $0.title == "source" }?.after == "text default 'literal : : value'::text")
        #expect(rows.first { $0.title == "is_active" }?.detail == "Drop column")
        #expect(rows.filter { $0.action == .removed }.count == 3)
        #expect(rows.allSatisfy { $0.before == nil })
        #expect(rows.first { $0.title == "nickname" }?.after == "display_name")
    }

    @Test func keepsActualPreviousDefinitionsEvenWhenTheyMatchTheName() throws {
        let before = "CREATE TABLE logs(text text, integer integer);"
        let after = "CREATE TABLE logs(text jsonb);"
        let rows = try #require(SemanticSQL.analyze(SemanticInput(path, before: before, after: after))?.items)
        let text = try #require(rows.first { $0.title == "text" })
        #expect(text.before == "text" && text.after == "jsonb")
        #expect(text.level == .critical && text.detail == "Column type changed")
        #expect(rows.first { $0.title == "integer" }?.before == "integer")
    }
}

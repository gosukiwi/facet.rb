require "minitest/autorun"
require_relative "../framework/facet/sqlite"

class SQLiteContractTest < Minitest::Test
  def test_bindings_and_transactions
    db = Facet::SQLite.open(":memory:")
    begin
      db.execute("CREATE TABLE items (value, optional)")
      result = db.transaction do
        db.execute("INSERT INTO items VALUES ($1, $2)", [42, nil])
        assert_equal [42, nil], db.get_first_row("SELECT value, optional FROM items WHERE value = $1", [42])
        :committed
      end
      assert_equal :committed, result
      assert_raises(RuntimeError) { db.transaction { db.execute("INSERT INTO items VALUES (9, NULL)"); raise "rollback" } }
      db.transaction do
        db.execute("INSERT INTO items VALUES (7, NULL)")
        assert_raises(StandardError) { db.transaction { } }
      end
      assert_equal [[42], [7]], db.execute("SELECT value FROM items ORDER BY rowid", [])
    ensure
      db.close
    end
  end
end

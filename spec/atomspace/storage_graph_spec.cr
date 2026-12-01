require "spec"
require "file_utils"
require "log/spec"
require "../../src/atomspace/atomspace"

private def storage_record(type : AtomSpace::AtomType, outgoing = [] of UInt64, name = "")
  AtomSpace::StoredAtomRecord.new(type, name, AtomSpace::SimpleTruthValue.new(0.7, 0.6), outgoing)
end

private def storage_graph_source
  source = AtomSpace::AtomSpace.new
  a = source.add_concept_node("a", AtomSpace::SimpleTruthValue.new(0.7, 0.6))
  b = source.add_concept_node("b")
  empty = source.add_link(AtomSpace::AtomType::LIST_LINK, [] of AtomSpace::Atom)
  inner = source.add_link(AtomSpace::AtomType::LIST_LINK, [a, b, a])
  outer = source.add_link(AtomSpace::AtomType::ORDERED_LINK, [inner, a, inner, empty])
  source.add_link(AtomSpace::AtomType::EVALUATION_LINK, [outer, inner])
  {source, a, b, empty, inner, outer}
end

private def assert_canonical_storage_graph(target : AtomSpace::AtomSpace)
  a = target.get_nodes_by_name("a").first
  b = target.get_nodes_by_name("b").first
  inner = target.find_link(AtomSpace::AtomType::LIST_LINK, [a, b, a]).not_nil!
  empty = target.find_link(AtomSpace::AtomType::LIST_LINK, [] of AtomSpace::Atom).not_nil!
  outer = target.find_link(AtomSpace::AtomType::ORDERED_LINK, [inner, a, inner, empty]).not_nil!
  root = target.find_link(AtomSpace::AtomType::EVALUATION_LINK, [outer, inner]).not_nil!
  inner.arity.should eq(3)
  outer.arity.should eq(4)
  empty.arity.should eq(0)
  inner.outgoing[0].same?(a).should be_true
  inner.outgoing[2].same?(a).should be_true
  outer.outgoing[0].same?(inner).should be_true
  outer.outgoing[2].same?(inner).should be_true
  root.outgoing[1].same?(inner).should be_true
  target.get_all_atoms.each do |atom|
    atom.outgoing.each do |child|
      target.get_atom(child.handle).not_nil!.same?(child).should be_true
    end
  end
  a.incoming.map(&.handle).sort.should eq([inner.handle, outer.handle].sort)
  inner.incoming.map(&.handle).sort.should eq([outer.handle, root.handle].sort)
  b.incoming.map(&.handle).should eq([inner.handle])
  # PostgreSQL's existing REAL columns round to single precision.
  a.truth_value.strength.should be_close(0.7, 1e-6)
  a.truth_value.confidence.should be_close(0.6, 1e-6)
end

describe AtomSpace::StorageGraph do
  it "reconstructs parent-first records in child-first dependency order" do
    records = {
      1_u64 => storage_record(AtomSpace::AtomType::ORDERED_LINK, [2_u64, 2_u64, 3_u64]),
      2_u64 => storage_record(AtomSpace::AtomType::LIST_LINK, [3_u64, 3_u64]),
      3_u64 => storage_record(AtomSpace::AtomType::CONCEPT_NODE, name: "shared"),
    }
    target = AtomSpace::AtomSpace.new
    existing = target.add_concept_node("shared", AtomSpace::SimpleTruthValue.new(0.7, 0.6))
    built = AtomSpace::StorageGraph.reconstruct(records, target)
    built[3_u64].same?(existing).should be_true
    built[1_u64].outgoing[0].same?(built[2_u64]).should be_true
    built[1_u64].outgoing[1].same?(built[2_u64]).should be_true
    built[2_u64].outgoing[0].same?(existing).should be_true
    target.size.should eq(3)
  end

  it "rejects dangling references and cycles before inserting or merging any atom" do
    [
      {1_u64 => storage_record(AtomSpace::AtomType::LIST_LINK, [9_u64])},
      {1_u64 => storage_record(AtomSpace::AtomType::LIST_LINK, [1_u64])},
      {
        1_u64 => storage_record(AtomSpace::AtomType::LIST_LINK, [2_u64]),
        2_u64 => storage_record(AtomSpace::AtomType::LIST_LINK, [1_u64]),
      },
    ].each do |records|
      records[3_u64] = storage_record(AtomSpace::AtomType::CONCEPT_NODE, name: "sentinel")
      target = AtomSpace::AtomSpace.new
      sentinel = target.add_concept_node("sentinel")
      previous_tv = sentinel.truth_value
      expect_raises(ArgumentError) { AtomSpace::StorageGraph.reconstruct(records, target) }
      target.size.should eq(1)
      sentinel.truth_value.same?(previous_tv).should be_true
      target.get_atom(sentinel.handle).not_nil!.same?(sentinel).should be_true
    end
  end

  it "collects each shared descendant once and rejects missing children" do
    records = {
      1_u64 => storage_record(AtomSpace::AtomType::LIST_LINK, [2_u64, 2_u64]),
      2_u64 => storage_record(AtomSpace::AtomType::LIST_LINK, [3_u64, 3_u64]),
      3_u64 => storage_record(AtomSpace::AtomType::CONCEPT_NODE, name: "leaf"),
    }
    reads = [] of UInt64
    collected = AtomSpace::StorageGraph.collect(1_u64) do |handle|
      reads << handle
      records[handle]?
    end
    reads.sort.should eq([1_u64, 2_u64, 3_u64])
    built = AtomSpace::StorageGraph.reconstruct(collected)
    built[1_u64].outgoing[0].same?(built[1_u64].outgoing[1]).should be_true
    records.delete(3_u64)
    expect_raises(ArgumentError, /Missing stored atom/) do
      AtomSpace::StorageGraph.collect(1_u64) { |handle| records[handle]? }
    end
  end

  it "loads a deep shared DAG iteratively instead of unfolding an exponential tree" do
    records = {0_u64 => storage_record(AtomSpace::AtomType::CONCEPT_NODE, name: "leaf")}
    5_000.times do |index|
      child = index.to_u64
      records[child + 1] = storage_record(AtomSpace::AtomType::LIST_LINK, [child, child])
    end
    built = AtomSpace::StorageGraph.reconstruct(records)
    built.size.should eq(5_001)
    built[5_000_u64].outgoing[0].same?(built[4_999_u64]).should be_true
    built[5_000_u64].outgoing[0].same?(built[5_000_u64].outgoing[1]).should be_true
  end
end

{% unless env("DISABLE_SQLITE3") == "1" %}
  describe AtomSpace::SQLiteStorageNode do
    [false, true].each do |use_pool|
      it "reopens nested/shared graphs into fresh and populated spaces (pool=#{use_pool})" do
        dir = File.join(Dir.tempdir, "crystalcog_sqlite_graph_#{Random::Secure.hex(6)}")
        path = File.join(dir, "atoms.db")
        storage = AtomSpace::SQLiteStorageNode.new("graph", path, use_pool: use_pool, pool_size: 2)
        reopened = AtomSpace::SQLiteStorageNode.new("reopened", path, use_pool: use_pool, pool_size: 2)
        begin
          source, a, b, empty, inner, outer = storage_graph_source
          storage.open.should be_true
          storage.store_atomspace(source).should be_true
          storage.close.should be_true
          reopened.open.should be_true
          fetched = reopened.fetch_atom(outer.handle).not_nil!
          fetched.arity.should eq(4)
          fetched.outgoing[0].same?(fetched.outgoing[2]).should be_true
          fetched.outgoing[0].outgoing[0].same?(fetched.outgoing[1]).should be_true
          fetched.outgoing[0].outgoing[2].same?(fetched.outgoing[1]).should be_true

          fresh = AtomSpace::AtomSpace.new
          Log.capture(DB::Log.source) do |logs|
            reopened.load_atomspace(fresh).should be_true
            # Exactly two SELECTs, plus transaction BEGIN/COMMIT; no per-atom
            # SELECTs even for nested/shared links or pooled connections.
            ["BEGIN",
             "SELECT handle, type, name, truth_strength, truth_confidence FROM atoms",
             "SELECT link_handle, target_handle, position FROM outgoing ORDER BY link_handle, position",
             "COMMIT"].each do |query|
              logs.next(:debug, "Executing query").entry.data[:query].as_s.should eq(query)
            end
            logs.empty
          end
          fresh.size.should eq(source.size)
          assert_canonical_storage_graph(fresh)

          populated = AtomSpace::AtomSpace.new
          existing_a = populated.add_concept_node("a", a.truth_value)
          existing_b = populated.add_concept_node("b", b.truth_value)
          existing_inner = populated.add_link(AtomSpace::AtomType::LIST_LINK, [existing_a, existing_b, existing_a], inner.truth_value)
          sentinel = populated.add_concept_node("sentinel")
          reopened.load_atomspace(populated).should be_true
          populated.size.should eq(source.size + 1)
          assert_canonical_storage_graph(populated)
          populated.find_link(AtomSpace::AtomType::LIST_LINK, [existing_a, existing_b, existing_a]).not_nil!.same?(existing_inner).should be_true
          populated.get_atom(sentinel.handle).not_nil!.same?(sentinel).should be_true
          reopened.load_atomspace(populated).should be_true
          populated.size.should eq(source.size + 1)
          assert_canonical_storage_graph(populated)
        ensure
          storage.close
          reopened.close
          FileUtils.rm_rf(dir)
        end
      end
    end

    ["dangling", "cycle", "self-cycle", "position-gap", "node-outgoing", "orphan-owner", "invalid-type"].each do |fault|
      it "rejects #{fault} without modifying a populated target" do
        dir = File.join(Dir.tempdir, "crystalcog_sqlite_invalid_#{Random::Secure.hex(6)}")
        path = File.join(dir, "atoms.db")
        storage = AtomSpace::SQLiteStorageNode.new("invalid", path, use_pool: false)
        begin
          source, a, b, empty, inner, outer = storage_graph_source
          storage.open.should be_true
          storage.store_atomspace(source).should be_true
          storage.close.should be_true
          DB.open("sqlite3:#{path}") do |db|
            case fault
            when "dangling"
              db.exec("UPDATE outgoing SET target_handle = '999999' WHERE link_handle = ? AND position = 0", inner.handle.to_s)
            when "cycle"
              db.exec("UPDATE outgoing SET target_handle = ? WHERE link_handle = ? AND position = 0", outer.handle.to_s, inner.handle.to_s)
            when "self-cycle"
              db.exec("UPDATE outgoing SET target_handle = ? WHERE link_handle = ? AND position = 0", inner.handle.to_s, inner.handle.to_s)
            when "position-gap"
              db.exec("UPDATE outgoing SET position = 9 WHERE link_handle = ? AND position = 0", inner.handle.to_s)
            when "node-outgoing"
              db.exec("INSERT INTO outgoing VALUES (?, ?, 0)", a.handle.to_s, b.handle.to_s)
            when "orphan-owner"
              db.exec("INSERT INTO outgoing VALUES ('999999', ?, 0)", a.handle.to_s)
            when "invalid-type"
              db.exec("UPDATE atoms SET type = 'ATOM' WHERE handle = ?", a.handle.to_s)
            end
          end
          storage.open.should be_true
          target = AtomSpace::AtomSpace.new
          sentinel = target.add_concept_node("a", AtomSpace::SimpleTruthValue.new(0.2, 0.3))
          previous_tv = sentinel.truth_value
          existing = target.add_link(AtomSpace::AtomType::LIST_LINK, [sentinel, sentinel])
          before = target.get_all_atoms.map(&.handle).sort
          storage.load_atomspace(target).should be_false
          target.get_all_atoms.map(&.handle).sort.should eq(before)
          sentinel.truth_value.same?(previous_tv).should be_true
          sentinel.incoming.map(&.handle).should eq([existing.handle])
          target.find_link(AtomSpace::AtomType::LIST_LINK, [sentinel, sentinel]).not_nil!.same?(existing).should be_true
          unless fault == "orphan-owner"
            storage.fetch_atom(outer.handle).should be_nil
          end
        ensure
          storage.close
          FileUtils.rm_rf(dir)
        end
      end
    end

    it "returns false/nil for disconnected load/fetch" do
      storage = AtomSpace::SQLiteStorageNode.new("closed", "/tmp/not-opened-storage-graph.db", use_pool: false)
      storage.load_atomspace(AtomSpace::AtomSpace.new).should be_false
      storage.fetch_atom(1_u64).should be_nil
    end
  end
{% end %}

{% unless env("DISABLE_POSTGRES") == "1" %}
  describe AtomSpace::PostgresStorageNode do
    it "compiles the shared SQL reconstruction path and rejects disconnected operations without a daemon" do
      storage = AtomSpace::PostgresStorageNode.new("closed", "unused", use_pool: false)
      storage.load_atomspace(AtomSpace::AtomSpace.new).should be_false
      storage.fetch_atom(1_u64).should be_nil
    end

    {% if env("CRYSTALCOG_TEST_PG_URL") %}
      # Opt-in only: store_atomspace replaces the tables in this disposable DB.
      it "reopens a real PostgreSQL graph with canonical identities and rejects cycles before mutation" do
        url = ENV["CRYSTALCOG_TEST_PG_URL"]
        connection = url.sub(/^postgres(?:ql)?:\/\//, "")
        storage = AtomSpace::PostgresStorageNode.new("pg-graph", connection, use_pool: false)
        reopened = AtomSpace::PostgresStorageNode.new("pg-reopened", connection, use_pool: false)
        begin
          source, a, b, empty, inner, outer = storage_graph_source
          storage.open.should be_true
          storage.store_atomspace(source).should be_true
          storage.close.should be_true
          reopened.open.should be_true
          fetched = reopened.fetch_atom(outer.handle).not_nil!
          fetched.outgoing[0].same?(fetched.outgoing[2]).should be_true
          fetched.outgoing[0].outgoing[0].same?(fetched.outgoing[1]).should be_true
          fresh = AtomSpace::AtomSpace.new
          reopened.load_atomspace(fresh).should be_true
          fresh.size.should eq(source.size)
          assert_canonical_storage_graph(fresh)
          populated = AtomSpace::AtomSpace.new
          existing_a = populated.add_concept_node("a", fresh.get_nodes_by_name("a").first.truth_value)
          existing_b = populated.add_concept_node("b", fresh.get_nodes_by_name("b").first.truth_value)
          existing_inner = populated.add_link(AtomSpace::AtomType::LIST_LINK, [existing_a, existing_b, existing_a])
          reopened.load_atomspace(populated).should be_true
          populated.size.should eq(source.size)
          assert_canonical_storage_graph(populated)
          populated.find_link(AtomSpace::AtomType::LIST_LINK, [existing_a, existing_b, existing_a]).not_nil!.same?(existing_inner).should be_true

          DB.open(url) do |db|
            db.exec("UPDATE outgoing SET target_handle = $1 WHERE link_handle = $2 AND position = 0", outer.handle.to_s, inner.handle.to_s)
          end
          sentinel = populated.add_concept_node("sentinel")
          before = populated.get_all_atoms.map(&.handle).sort
          previous_tv = existing_a.truth_value
          reopened.load_atomspace(populated).should be_false
          populated.get_all_atoms.map(&.handle).sort.should eq(before)
          existing_a.truth_value.same?(previous_tv).should be_true
          populated.get_atom(sentinel.handle).not_nil!.same?(sentinel).should be_true
          reopened.fetch_atom(outer.handle).should be_nil
        ensure
          storage.close
          reopened.close
        end
      end
    {% end %}
  end
{% end %}

{% unless env("DISABLE_ROCKSDB") == "1" %}
  describe AtomSpace::RocksDBStorageNode do
    it "reopens shared nested links in canonical dependency order" do
      dir = File.join(Dir.tempdir, "crystalcog_rocks_graph_#{Random::Secure.hex(6)}")
      storage = AtomSpace::RocksDBStorageNode.new("rocks-graph", dir)
      reopened = AtomSpace::RocksDBStorageNode.new("rocks-reopened", dir)
      begin
        source, a, b, empty, inner, outer = storage_graph_source
        storage.open.should be_true
        storage.store_atomspace(source).should be_true
        storage.close.should be_true
        reopened.open.should be_true
        fetched = reopened.fetch_atom(outer.handle).not_nil!
        fetched.outgoing[0].same?(fetched.outgoing[2]).should be_true
        fetched.outgoing[0].outgoing[0].same?(fetched.outgoing[1]).should be_true
        target = AtomSpace::AtomSpace.new
        target.add_concept_node("a", a.truth_value)
        reopened.load_atomspace(target).should be_true
        target.size.should eq(source.size)
        assert_canonical_storage_graph(target)
      ensure
        storage.close
        reopened.close
        FileUtils.rm_rf(dir)
      end
    end

    it "rejects a dangling nested reference before changing a populated target" do
      dir = File.join(Dir.tempdir, "crystalcog_rocks_invalid_#{Random::Secure.hex(6)}")
      storage = AtomSpace::RocksDBStorageNode.new("rocks-invalid", dir)
      begin
        source, a, b, empty, inner, outer = storage_graph_source
        storage.open.should be_true
        storage.store_atomspace(source).should be_true
        storage.close.should be_true
        db = RocksDB::Database.new(dir)
        begin
          db.delete("atom:#{a.handle}")
        ensure
          db.close
        end
        storage.open.should be_true
        target = AtomSpace::AtomSpace.new
        sentinel = target.add_concept_node("b")
        previous_tv = sentinel.truth_value
        storage.load_atomspace(target).should be_false
        target.size.should eq(1)
        sentinel.truth_value.same?(previous_tv).should be_true
        storage.fetch_atom(outer.handle).should be_nil
      ensure
        storage.close
        FileUtils.rm_rf(dir)
      end
    end
  end
{% end %}

require "./atom"
{% unless env("DISABLE_SQLITE3") == "1" && env("DISABLE_POSTGRES") == "1" %}
  require "db"
{% end %}

module AtomSpace
  # The existing SQL/RocksDB formats persist simple strength/confidence values.
  # Keep their format and truth-value behavior unchanged while remapping handles.
  record StoredAtomRecord, type : AtomType, name : String,
    truth_value : TruthValue, outgoing : Array(Handle)

  module StorageGraph
    # Read a reachable subgraph once per persisted handle, without recursion or
    # nested database result sets. Missing descendants are errors, not omissions.
    def self.collect(root : Handle, &read : Handle -> StoredAtomRecord?) : Hash(Handle, StoredAtomRecord)
      records = {} of Handle => StoredAtomRecord
      pending = [root]
      while handle = pending.pop?
        next if records.has_key?(handle)
        record = yield handle
        raise ArgumentError.new("Missing stored atom #{handle}") unless record
        records[handle] = record
        record.outgoing.each { |child| pending << child unless records.has_key?(child) }
      end
      records
    end

    # Kahn's algorithm is bounded by the finite records/edges, not the unfolded
    # tree or call-stack depth. Repeated references count as repeated edges.
    # Finish all validation BEFORE add_atom can mutate a populated target (TV
    # merging included). Nodes and empty links are ready immediately.
    def self.order(records : Hash(Handle, StoredAtomRecord)) : Array(Handle)
      remaining = {} of Handle => Int32
      parents = {} of Handle => Array(Handle)
      ready = [] of Handle
      records.each do |handle, record|
        unless record.type.node? || record.type.link?
          raise ArgumentError.new("Invalid stored atom type #{record.type}")
        end
        if record.type.node? && !record.outgoing.empty?
          raise ArgumentError.new("Stored node #{handle} has outgoing references")
        end
        remaining[handle] = record.outgoing.size
        ready << handle if record.outgoing.empty?
        record.outgoing.each do |child|
          raise ArgumentError.new("Dangling stored reference #{handle} -> #{child}") unless records.has_key?(child)
          (parents[child] ||= [] of Handle) << handle
        end
      end

      ordered = [] of Handle
      while handle = ready.pop?
        ordered << handle
        if dependents = parents[handle]?
          dependents.each do |parent|
            remaining[parent] -= 1
            ready << parent if remaining[parent] == 0
          end
        end
      end
      raise ArgumentError.new("Cycle in stored atom graph") unless ordered.size == records.size
      ordered
    end

    def self.reconstruct(records : Hash(Handle, StoredAtomRecord), target : AtomSpace? = nil) : Hash(Handle, Atom)
      ordered = order(records)
      canonical = {} of Handle => Atom
      ordered.each do |handle|
        record = records[handle]
        atom = if record.type.node?
                 Node.new(record.type, record.name, record.truth_value)
               else
                 Link.new(record.type, record.outgoing.map { |child| canonical[child] }, record.truth_value)
               end
        canonical[handle] = target ? target.add_atom(atom) : atom
      end
      canonical
    end
  end

  # SQLite and PostgreSQL share the existing tables. Read each table exactly
  # once for full loads; callers use one transaction/snapshot for both queries.
  {% unless env("DISABLE_SQLITE3") == "1" && env("DISABLE_POSTGRES") == "1" %}
    module SQLStorageRecords
      def self.read_all(conn : DB::Connection) : Hash(Handle, StoredAtomRecord)
        records = {} of Handle => StoredAtomRecord
        conn.query("SELECT handle, type, name, truth_strength, truth_confidence FROM atoms") do |rs|
          while rs.move_next
            handle = Handle.new(rs.read(String))
            type = AtomType.parse(rs.read(String))
            name = rs.read(String)
            # PostgreSQL REAL decodes as Float32; SQLite REAL as Float64.
            tv = SimpleTruthValue.new(rs.read(Float32 | Float64).to_f64, rs.read(Float32 | Float64).to_f64)
            raise ArgumentError.new("Duplicate stored handle #{handle}") if records.has_key?(handle)
            records[handle] = StoredAtomRecord.new(type, name, tv, [] of Handle)
          end
        end
        conn.query("SELECT link_handle, target_handle, position FROM outgoing ORDER BY link_handle, position") do |rs|
          while rs.move_next
            parent = Handle.new(rs.read(String))
            child = Handle.new(rs.read(String))
            position = rs.read(Int32 | Int64)
            record = records[parent]?
            raise ArgumentError.new("Missing outgoing owner #{parent}") unless record
            raise ArgumentError.new("Invalid outgoing position for #{parent}") unless position == record.outgoing.size
            record.outgoing << child
          end
        end
        records
      end

      def self.read_one(conn : DB::Connection, handle : Handle, parameter : String) : StoredAtomRecord?
        record = nil.as(StoredAtomRecord?)
        conn.query("SELECT type, name, truth_strength, truth_confidence FROM atoms WHERE handle = #{parameter}", handle.to_s) do |rs|
          if rs.move_next
            type = AtomType.parse(rs.read(String))
            name = rs.read(String)
            tv = SimpleTruthValue.new(rs.read(Float32 | Float64).to_f64, rs.read(Float32 | Float64).to_f64)
            record = StoredAtomRecord.new(type, name, tv, [] of Handle)
          end
        end
        return nil unless entry = record
        conn.query("SELECT target_handle, position FROM outgoing WHERE link_handle = #{parameter} ORDER BY position", handle.to_s) do |rs|
          while rs.move_next
            child = Handle.new(rs.read(String))
            position = rs.read(Int32 | Int64)
            raise ArgumentError.new("Invalid outgoing position for #{handle}") unless position == entry.outgoing.size
            entry.outgoing << child
          end
        end
        entry
      end
    end
  {% end %}
end

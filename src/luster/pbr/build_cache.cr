require "json"
require "digest/sha256"

module Luster
  module PBR
    # Lightweight `.luster-cache.json` tracking input file digests and output artifacts.
    class BuildCache
      class Entry
        include JSON::Serializable

        property signature : String
        property outputs : Array(String)

        def initialize(@signature : String, @outputs : Array(String))
        end
      end

      include JSON::Serializable

      property version : Int32
      property entries : Hash(String, Entry)

      def initialize(@version : Int32 = 1, @entries : Hash(String, Entry) = {} of String => Entry)
      end

      def self.load(path : String) : BuildCache
        return new unless File.file?(path)
        from_json(File.read(path))
      rescue
        new
      end

      def save(path : String) : Nil
        dir = File.dirname(path)
        Luster.mkdir_p(dir)
        File.write(path, to_pretty_json)
      rescue ex : File::Error
        raise Error.new("Cannot write cache '#{path}': #{ex.message}")
      end

      def up_to_date?(name : String, out_dir : String, sig : String) : Bool
        entry = @entries[cache_key(name, out_dir)]?
        return false unless entry
        return false unless entry.signature == sig
        return false if entry.outputs.empty?
        entry.outputs.all? { |path| File.file?(path) }
      end

      def outputs_for(name : String, out_dir : String) : Array(String)
        @entries[cache_key(name, out_dir)]?.try(&.outputs) || [] of String
      end

      def record(name : String, out_dir : String, sig : String, outputs : Array(String)) : Nil
        @entries[cache_key(name, out_dir)] = Entry.new(sig, outputs)
      end

      def self.compute_signature(set : Set, options : CookOptions) : String
        digest = Digest::SHA256.new
        digest.update(set.name)
        digest.update("\n")
        digest.update("preserve=#{set.preserve_filename?}|shared=#{set.shared_slots.map(&.label).sort!.join(",")}\n")
        digest.update(options.options_signature)
        digest.update("\n")

        set.slots.keys.sort_by!(&.label).each do |slot|
          path = set.slots[slot]
          digest.update(slot.label)
          digest.update(":")
          digest.update(File.basename(path))
          digest.update(":")
          digest.file(path)
          digest.update("\n")
        end

        digest.final.hexstring
      end

      private def cache_key(name : String, out_dir : String) : String
        "#{File.expand_path(out_dir)}::#{name}"
      end
    end
  end
end

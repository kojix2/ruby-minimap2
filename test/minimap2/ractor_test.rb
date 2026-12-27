# frozen_string_literal: true

require_relative "../test_helper"

class Minimap2RactorTest < Minitest::Test
  def test_independent_aligners_in_ractors
    path = File.expand_path("../../ext/minimap2/test/MT-human.fa", __dir__)
    aligner = MM2::Aligner.new(path)
    query = aligner.seq("MT_human", 100, 300)
    mate = MM2.revcomp(aligner.seq("MT_human", 300, 500))
    expected = aligner.align(query, mate, cs: true, md: true).map(&:to_h)
    refute_empty expected

    workers = Array.new(3) do
      Ractor.new(path, query, mate) do |reference, first, second|
        worker = Minimap2::Aligner.new(reference, n_threads: 1)
        begin
          5.times.map { worker.align(first, second, cs: true, md: true).map(&:to_h) }
        ensure
          worker.free_index
        end
      end
    end

    workers.each do |worker|
      assert_equal Array.new(5, expected), ractor_result(worker)
    end
  end

  def test_fastx_and_cli_in_a_ractor
    path = File.expand_path("../../ext/minimap2/test/MT-human.fa", __dir__)
    verbosity = MM2.verbose
    worker = Ractor.new(path) do |reference|
      record = Minimap2.fastx_read(reference).first
      index = Minimap2::Aligner.new(seq: record[1])
      begin
        [record[0], index.n_seq, Minimap2.execute("--version"), Minimap2.verbose]
      ensure
        index.free_index
      end
    end

    assert_equal ["MT_human", 1, 0, verbosity], ractor_result(worker)
    assert_equal verbosity, MM2.verbose
  end

  private

  def ractor_result(worker)
    worker.respond_to?(:value) ? worker.value : worker.take
  end
end

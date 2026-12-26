# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Runs a block for every item, each in a fiber. A block that asks something waits until the others ask something too,
  # or have ended. Then all questions are answered together.
  class Rounds
    # respond gets the questions of a round, and returns for each an answer, or an error to raise where it was asked.
    #: (^(Array[untyped]) -> Array[untyped] respond) -> void
    def initialize(respond)
      @respond = respond
      @fibers = [] #: Array[Fiber]
      @failure = nil #: Exception?
    end

    # Returns what the block returns for each item. An error that a block does not rescue is raised in all the others,
    # so that they do not take it for a regular end, and commit a transaction for example.
    #: [T, R] (Enumerable[T] items) { (T) -> R } -> Array[R]
    def run(items, &block)
      results = [] #: Array[untyped]
      items.each_entry do |item| # each would drop the index of each_with_index
        fiber = Fiber.new(blocking: true) { block.call(item) } # a scheduler must not resume it
        @fibers << fiber
        results << fiber.resume
      end
      until (waiting = @fibers.each_index.select { |index| @fibers.fetch(index).alive? }).empty?
        answers = @respond.call(waiting.map { |index| results[index] })
        waiting.zip(answers) { |index, answer| results[index] = resume(@fibers.fetch(index), answer) }
      end
      results
    rescue Exception => e # rubocop:disable Lint/RescueException
      @failure = e
      @fibers.each { |fiber| fail_block(fiber, e) }
      raise
    end

    # Returns the answer to the question of a block.
    #: (untyped question) -> untyped
    def ask(question)
      failure = @failure
      raise failure if failure
      return Fiber.yield(question) if @fibers.include?(Fiber.current)

      # The block runs something in a fiber of its own, as Enumerator#next does, or in a thread.
      answer = @respond.call([question]).first
      answer.is_a?(Exception) ? raise(answer) : answer
    end

    private

    #: (Fiber fiber, untyped answer) -> untyped
    def resume(fiber, answer) = answer.is_a?(Exception) ? fiber.raise(answer) : fiber.resume(answer)

    #: (Fiber fiber, Exception error) -> void
    def fail_block(fiber, error)
      fiber.raise(error) if fiber.alive?
    rescue Exception # rubocop:disable Lint/RescueException -- run raises the first error
      nil
    end
  end
  private_constant :Rounds
end

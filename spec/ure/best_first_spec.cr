require "spec"
require "../../src/ure/ure"

private def var(name : String) : AtomSpace::Atom
  AtomSpace::VariableNode.new(name).as(AtomSpace::Atom)
end

private def concept(name : String) : AtomSpace::Atom
  AtomSpace::Node.new(AtomSpace::AtomType::CONCEPT_NODE, name).as(AtomSpace::Atom)
end

# (Evaluation predicate (List a b)) beside any AtomSpace, for patterns and goals.
private def relation(predicate : String, a : AtomSpace::Atom, b : AtomSpace::Atom) : AtomSpace::Atom
  AtomSpace::Link.new(AtomSpace::AtomType::EVALUATION_LINK, [
    AtomSpace::Node.new(AtomSpace::AtomType::PREDICATE_NODE, predicate).as(AtomSpace::Atom),
    AtomSpace::Link.new(AtomSpace::AtomType::LIST_LINK, [a, b]).as(AtomSpace::Atom),
  ] of AtomSpace::Atom).as(AtomSpace::Atom)
end

private def fact(space : AtomSpace::AtomSpace, predicate : String, a : String, b : String,
                 strength : Float64, confidence : Float64) : AtomSpace::Atom
  space.add_evaluation_link(space.add_predicate_node(predicate),
    space.add_list_link([space.add_concept_node(a), space.add_concept_node(b)] of AtomSpace::Atom),
    AtomSpace::SimpleTruthValue.new(strength, confidence))
end

# (Evaluation number x) beside any AtomSpace, and the number after x.
private def number(x : AtomSpace::Atom) : AtomSpace::Atom
  AtomSpace::Link.new(AtomSpace::AtomType::EVALUATION_LINK, [
    AtomSpace::Node.new(AtomSpace::AtomType::PREDICATE_NODE, "number").as(AtomSpace::Atom), x,
  ] of AtomSpace::Atom).as(AtomSpace::Atom)
end

private def after(x : AtomSpace::Atom) : AtomSpace::Atom
  AtomSpace::Link.new(AtomSpace::AtomType::LIST_LINK, [x] of AtomSpace::Atom).as(AtomSpace::Atom)
end

private def depth_of(x : AtomSpace::Atom) : Int32
  x.is_a?(AtomSpace::Link) ? 1 + depth_of(x.outgoing[0]) : 0
end

describe "URE best-first proof search" do
  it "takes the proof with the better evidence, though a rule for a weaker one comes first" do
    space = AtomSpace::AtomSpace.new
    fact(space, "rumour", "ann", "vase", 0.3, 0.2)
    fact(space, "witnessed", "ann", "vase", 0.9, 0.99)
    chainer = URE::BackwardChainer.new(space)
    chainer.add_rule(URE::PatternRule.new("from rumour",
      [relation("rumour", var("$X"), var("$Y"))], relation("broke", var("$X"), var("$Y"))))
    chainer.add_rule(URE::PatternRule.new("from a witness",
      [relation("witnessed", var("$X"), var("$Y"))], relation("broke", var("$X"), var("$Y"))))

    proofs = chainer.prove(relation("broke", concept("ann"), concept("vase")))
    proofs.size.should eq(1)
    # The rumour leaves its conclusion uncertain by 1/w = 4 at worst, the
    # witness by 1/99, so the witness is heard first and settles the goal.
    # The rumour's rule is never applied: nothing of it is pooled in.
    broke = proofs[0][0].truth_value
    broke.strength.should be_close(0.9, 1e-9)
    broke.confidence.should be_close(0.99, 1e-9)
  end

  it "gives the answers to a goal with a variable cheapest first" do
    space = AtomSpace::AtomSpace.new
    fact(space, "likes", "ann", "eve", 0.8, 0.5)  # uncertain by 1
    fact(space, "likes", "ann", "bea", 0.8, 0.99) # by 1/99
    fact(space, "likes", "ann", "cal", 0.8, 1.0)  # not at all
    fact(space, "friend", "ann", "dan", 1.0, 1.0)
    chainer = URE::BackwardChainer.new(space)
    chainer.add_rule(URE::PatternRule.new("friends like each other",
      [relation("friend", var("$A"), var("$B"))], relation("likes", var("$A"), var("$B"))))

    liked = chainer.prove(relation("likes", concept("ann"), var("$who"))).map { |(_, bindings)| bindings["$who"].name }
    # dan's proof is certain too, but takes a rule step that cal's does not.
    liked.should eq(%w(cal dan bea eve))
  end

  it "stops a rule that builds ever larger atoms from its own at the depth limit" do
    {10, 3}.each do |limit|
      space = AtomSpace::AtomSpace.new
      space.add_link(AtomSpace::AtomType::EVALUATION_LINK,
        [space.add_predicate_node("number"), space.add_concept_node("zero")] of AtomSpace::Atom)
      chainer = URE::BackwardChainer.new(space, max_depth: limit)
      chainer.add_rule(URE::PatternRule.new("successor", [number(var("$X"))], number(after(var("$X")))))

      found = chainer.prove(number(var("$n"))).map { |(_, bindings)| depth_of(bindings["$n"]) }
      # zero, then one rule step for each number after it, smallest first.
      found.should eq((0..limit).to_a)
      chainer.prove(number(after(after(after(concept("zero")))))).size.should eq(1)
    end
  end
end

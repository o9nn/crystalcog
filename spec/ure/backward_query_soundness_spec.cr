require "spec"
require "../../src/ure/ure"

describe "URE backward query soundness" do
  it "does not report an unrelated stored premise as proof of an absent goal" do
    space = AtomSpace::AtomSpace.new
    a = space.add_concept_node("soundness-a")
    b = space.add_concept_node("soundness-b")
    c = space.add_concept_node("soundness-c")
    premise = space.add_inheritance_link(a, b, AtomSpace::SimpleTruthValue.new(0.8, 0.9))
    goal = AtomSpace::InheritanceLink.new(a, c)
    chainer = URE::BackwardChainer.new(space, max_depth: 3, max_iterations: 1)
    chainer.add_default_rules
    before = space.get_all_atoms.map(&.handle)

    chainer.do_chain(goal).should be_empty
    chainer.query(goal).should be_false
    space.find_equivalent(goal).should be_nil
    space.get_all_atoms.map(&.handle).should eq(before)
    space.contains?(premise).should be_true
  end

  it "does not insert invented intermediate premises while searching an empty graph" do
    space = AtomSpace::AtomSpace.new
    goal = AtomSpace::InheritanceLink.new(
      AtomSpace::ConceptNode.new("soundness-missing-a"),
      AtomSpace::ConceptNode.new("soundness-missing-b"))
    chainer = URE::BackwardChainer.new(space, max_depth: 3, max_iterations: 1)
    chainer.add_default_rules

    chainer.do_chain(goal).should be_empty
    chainer.query(goal).should be_false
    space.size.should eq(0)
  end

  it "reports failure through the public engine when its goal cannot be proved" do
    space = AtomSpace::AtomSpace.new
    a = space.add_concept_node("soundness-engine-a")
    b = space.add_concept_node("soundness-engine-b")
    c = space.add_concept_node("soundness-engine-c")
    space.add_inheritance_link(a, b)
    goal = AtomSpace::InheritanceLink.new(a, c)
    engine = URE.create_engine(space)
    before = space.size

    engine.backward_chain(goal).should be_false
    engine.mixed_engine.execute_strategy(URE::InferenceStrategy::BACKWARD_ONLY, goal, 1.0).should be_empty
    space.find_equivalent(goal).should be_nil
    space.size.should eq(before)
  end

  it "returns only the canonical goal actually derived, not the premises used" do
    space = AtomSpace::AtomSpace.new
    a = space.add_concept_node("soundness-chain-a")
    b = space.add_concept_node("soundness-chain-b")
    c = space.add_concept_node("soundness-chain-c")
    tv = AtomSpace::SimpleTruthValue.new(0.9, 0.8)
    space.add_inheritance_link(a, b, tv)
    space.add_inheritance_link(b, c, tv)
    goal = AtomSpace::InheritanceLink.new(a, c)
    chainer = URE::BackwardChainer.new(space)
    chainer.add_default_rules

    results = chainer.do_chain(goal)
    results.size.should eq(1)
    canonical = space.find_link(AtomSpace::AtomType::INHERITANCE_LINK, a, c).not_nil!
    results.first.should be(canonical)
    canonical.truth_value.strength.should be_close(0.81, 1e-12)
    canonical.truth_value.confidence.should be_close(0.576, 1e-12)
    chainer.query(goal).should be_true
    chainer.do_chain(goal).first.should be(canonical)
  end

  it "returns only ground proofs matching a goal with variables" do
    space = AtomSpace::AtomSpace.new
    a = space.add_concept_node("soundness-variable-a")
    b = space.add_concept_node("soundness-variable-b")
    c = space.add_concept_node("soundness-variable-c")
    tv = AtomSpace::SimpleTruthValue.new(0.9, 0.8)
    space.add_inheritance_link(a, b, tv)
    space.add_inheritance_link(b, c, tv)
    goal = AtomSpace::InheritanceLink.new(a, AtomSpace::VariableNode.new("$kind"))
    chainer = URE::BackwardChainer.new(space)
    chainer.add_default_rules

    results = chainer.do_chain(goal)
    results.map { |atom| atom.as(AtomSpace::Link)[1].name }.sort.should eq([b.name, c.name])
    results.all? { |atom| URE::Unifier.ground?(atom) && URE::Unifier.unifiable?(goal, atom) }.should be_true
    results.all? { |atom| space.contains?(atom) }.should be_true
  end

  it "does not turn a proved conjunction part into proof of the whole goal" do
    space = AtomSpace::AtomSpace.new
    person = space.add_concept_node("soundness-person")
    arguments = space.add_list_link([person])
    known = space.add_evaluation_link(space.add_predicate_node("soundness-known"), arguments,
      AtomSpace::SimpleTruthValue.new(0.9, 0.8))
    missing = AtomSpace::EvaluationLink.new(AtomSpace::PredicateNode.new("soundness-missing"), arguments)
    goal = AtomSpace::AndLink.new([known, missing] of AtomSpace::Atom)
    chainer = URE::BackwardChainer.new(space, max_depth: 3, max_iterations: 1)
    chainer.add_default_rules
    before = space.size

    chainer.do_chain(goal).should be_empty
    chainer.query(goal).should be_false
    space.find_equivalent(goal).should be_nil
    space.size.should eq(before)
  end
end

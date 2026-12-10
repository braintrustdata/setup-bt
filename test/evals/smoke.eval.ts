import { Eval } from "braintrust";

Eval(process.env.SETUP_BT_TEST_PROJECT ?? "setup-bt-ci", {
  experimentName: process.env.SETUP_BT_TEST_EXPERIMENT ?? "setup-bt-eval-action",
  data: [{ input: "hello", expected: "HELLO" }],
  task: (input) => input.toUpperCase(),
  scores: [
    function ExactMatch({ output, expected }) {
      return output === expected ? 1 : 0;
    },
  ],
});

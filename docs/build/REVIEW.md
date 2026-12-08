# Review questions

Printed by `python3 scripts/docs.py pack <area> --review`. One area per review: a small question gets a checkable answer.

## One area

You are reviewing the area `<area>` of Sync, a double-entry accounting app where PostgreSQL enforces every rule. Below are its rules, then its SQL with line numbers. A comment such as `-- C8.4` in the SQL names the rule the statement enforces. Files marked "(extract)" show only the statements of other areas that enforce a rule of this one.

Go through the rules of `<area>` one by one, in order. Rules that only a screen, a job, a seed or a plugin not built yet can enforce: list their ids together at the end.

For each remaining rule, give one line:

`<id> · enforced | wrong | missing · <file>:<line> · <what the SQL does>`

Then, for each `wrong` or `missing` only, give:
- the exact call or sequence of calls that shows it, with values;
- what happens, and what the rule says should happen;
- the smallest fix.

Then answer three questions:
1. Does any statement do something no rule asks for?
2. Can a role reach data or a function the rules deny it?
3. Can two users acting at the same moment break a rule?

Do not propose features, renames or style changes. If you cannot write the calls that show a fault, put it under "Not proven".

## Rules only

You are reviewing the rules of the area `<area>` of Sync, a double-entry accounting app where PostgreSQL enforces every rule. Its own migration does not exist yet. Below are its rules, tables, error codes and tests.

Find only problems that would make two careful builders write different code, or make the code impossible:
1. Two rules that contradict each other.
2. A rule that its `## Tables` block or a function's parameters cannot satisfy.
3. A case the rules allow but do not decide. Give the values.
4. A test that no rule supports, or a rule that matters and that no test would catch.

For each problem give one line, `<ids> · contradiction | impossible | undecided | untested · <the problem>`, then an example with values, then the smallest change of text.

Do not propose features. If a section has no problem, say so.

## Areas together

You are reviewing how these areas of Sync fit together: `<area>`. Sync is a double-entry accounting app where PostgreSQL enforces every rule. Look only at what passes between them. SQL is included where it exists.

1. List each thing one area takes from another: a function, a table, a view, a `meta` key, a lock, a trigger order.
2. For each, say whether both sides agree on name, parameters, meaning, moment and who may call it.
3. Find sequences of actions across the areas that end in a state a rule forbids. Give the calls, with values.

For each problem give one line, `<ids> · <area> ↔ <area> · <the problem>`, then the sequence, then the smallest fix. If you cannot write the sequence, put it under "Not proven".

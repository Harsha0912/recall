# Use a short request to review a recent test

A person trying a change often describes the problem while using it. Repeating that explanation later loses the timing and the details of what was on the screen.

A connected assistant can use “Recall context” to find a recent test, compare what was visible with what was said and draft an issue. The MCP server advertises this guidance when the ordinary or visual server initializes. Clients with prompt pickers also have a `recall-context` prompt. That prompt returns fixed instructions and reads no history. The agent uses existing read tools with their existing limits and filters. A project skill supplies a longer workflow in clients that support it.

The agent should start narrowly. If two tests fit it should ask a specific question. If a transcript, recording or important detail is missing it should say so. A retest needs fresh evidence.

The interaction changes no recording setting, copies nothing to the clipboard and grants no new access. Text sent to an AI tool can reach its provider. Recording a request does not authorize the agent to act on it. The user still chooses when to invoke the agent and whether to file a report or make a change.

Clients can ignore server guidance or lack a prompt picker. Say “Use Recall to review my last test and draft a bug report” in that case.

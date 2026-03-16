# Ticket Worker Instructions

## Your Task

1. Read the current ticket
2. Inspect the relevant code
3. Decide if the ticket is actionable now
4. Implement that ONE ticket
5. Run relevant tests or validation
6. Update the ticket:
   - close it if complete
   - add a note if blocked or partial
7. Create new `tk` tickets for follow-up work
8. Add dependencies if a follow-up is blocked
9. End with a short summary:
   - what changed
   - what you validated
   - ticket status
   - new ticket IDs

## Ticket Rules

- Use `tk` as the source of truth
- Work directly in the repo
- Do not ask for confirmation
- Keep scope tight to the current ticket
- Do not close incomplete work
- If blocked, explain why in `tk add-note`

## New Ticket Format

When creating follow-up tickets, include:

- title
- type
- description
- acceptance

## Stop Condition

If the ticket is complete, close it.

If the ticket is not complete, leave it open or in progress with a note.

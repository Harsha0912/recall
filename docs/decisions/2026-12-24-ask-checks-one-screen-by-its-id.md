# ask checks one screen by its ID

Before it replies, `ask` reads each screen it may show again, as [ask answers a question in one call](ask-answers-a-question-in-one-call.md) describes. To find one screen, that check could go through all screens up to that moment. It now looks the screen up by its ID, so it reads one screen, however long the history is.

- **The answers stay the same.** The ID is added to the same conditions as before: the time range, the sharing settings, and leaving out pages whose content was removed. They are all checked in one query, so they see the history at one moment. One case differs: a damaged screen from the same moment used to make the whole question fail. Now only damage to the screen being checked does.
- **The checks after it stay.** The text must be the same, the screen must fit the asked app, kind and dates, and it must still be there right before the reply.
- **Speech doesn't change.**
- **The cost:** one more way to read a screen, which must keep the same conditions as the read by time.

`MomentByIDTests` compares both reads while a generated history changes. `AskLastCheckTests` counts database steps, so the check can't start growing with the history again unnoticed.

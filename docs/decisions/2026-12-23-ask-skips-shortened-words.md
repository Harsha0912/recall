# ask skips shortened words such as "I'm" and "we'd"

`ask` treats a word with a mark inside it as an identifier, which must appear in a result. That is right for "ABC-123" and "O'Brien". It also caught "I'm", "I've", "we'd" and "what'd", so "I'm trying to remember what the harbor budget is" marked every good result weak for lacking "I'm".

A word is now skipped when it starts with a word from a fixed list, such as "I", "what" or "would", and the rest are 'm, 'd, 'll, 're or 've. "O'Brien", "d'Or" and "OK'd" stay words to find. "Isn't" and "didn't" still mark the question as negative. "Who'd" now counts as asking who, like "who", so the note about speaker labels still comes with it.

If nothing else is left to search for, as in "What did I say I'd do today?", the shortened word stays a search word, as before.

"I'm trying" now reads like "I am trying", so "trying" is still a search word. A question without an answer that starts with "I'm" was marked weak if its results lacked "I'm". Many of those now sound sure, as they already do with "I am". Of 48 such questions with "I'm trying to remember," in front, 1 sounded sure before and 35 do now. Asked without that start, 44 did, before and after.

Does an AI app then believe a reply that has no answer in it? In a test it didn't. One model got 30 questions on generated history, once with each version. Of the 20 without an answer, 15 were about things that never happened. It said so for all 20 both times, although the first reply now sounded sure in each. It also got the 10 with an answer right both times. With 20 questions, a real rate of about 14% wrong could still go unseen, and other models weren't tried.

Measured with a Python copy of `ask` on generated history, word search only, before the rule was limited to that list: of 30 ordinary questions with "I'm trying to remember," in front, right answers not marked weak went from 0 to 14. As written, without that start, it was 11 before and after. Why the longer form finds three more wasn't checked; "trying" counts as a matched word and may explain it.

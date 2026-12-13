using System;
using System.Drawing;
using System.Windows.Forms;

namespace ProseWindows
{
    internal sealed partial class Writer
    {
        // This is a one-step preview of an opening and, in Email, punctuation.
        // Never split and rebuild a sentence or normalize the remaining text.
        private sealed class StyleDraft
        {
            internal string Before, After;
            internal int Start, Count;
        }

        private StyleDraft preview;
        private Button styleButton;
        private Label styleHint;
        internal bool StyleActive { get { return preview != null; } }

        private void SetUpStyle()
        {
            if (compact || kind > 1) return;
            styleHint = BottomLeft(AddLabel("", 108, 379, 324, 24, 13, Muted, false));
            styleButton = BottomLeft(Command("Style   F6", 465, 501, 107, ToggleStyle, false));
            styleButton.AccessibleDescription = kind == 0 ?
                "Shorten an opening I will in Review. F6 restores the original." :
                "Capitalize an opening I will and finish a plain sentence. F6 restores the original.";
            RefreshStyle();
        }

        private static bool PlainEnding(string text)
        {
            // Do not add punctuation to a final URL, address, date, filename,
            // handle, quoted phrase, space or existing punctuation mark.
            if (!Char.IsLetterOrDigit(text[text.Length - 1])) return false;
            for (int i = text.Length - 1; i >= 0 && !Char.IsWhiteSpace(text[i]); --i)
                if (!Char.IsLetterOrDigit(text[i])) return false;
            return true;
        }

        private static readonly string[] Introductions = {
            "I just wanted to let you know that ",
            "I wanted to let you know that ",
            "Just wanted to let you know that "
        };

        // "Will" can itself be a verb. Contract only before a known verb,
        // never an arbitrary next token such as "my" in "I will my house".
        private static readonly string[] FutureVerbs = {
            "ask","arrive","be","bring","buy","call","check","come","confirm","cover",
            "do","drop","email","finish","follow","get","give","go","have","help",
            "join","keep","leave","let","look","make","meet","move","pay","pick",
            "post","read","reply","review","run","see","send","share","show","sign",
            "start","stay","stop","take","talk","tell","text","try","update","wait",
            "work","write"
        };

        private string SuggestStyle(string draft)
        {
            if (draft.IndexOf('\n') >= 0 || draft.IndexOf('\r') >= 0) return null;
            string original = draft;
            // One exact, optional lead-in only. Never skim ahead to the next
            // "I will" and accidentally discard a condition or uncertainty.
            foreach (string prefix in Introductions)
            {
                if (draft.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                {
                    draft = draft.Substring(prefix.Length);
                    break;
                }
            }
            if (draft.Length <= 7 ||
                !(draft.StartsWith("i will ", StringComparison.Ordinal) ||
                  draft.StartsWith("I will ", StringComparison.Ordinal)) ||
                !Char.IsLetter(draft[7])) return null;
            if (kind == 0)
            {
                int end = 7;
                while (end < draft.Length && Char.IsLetter(draft[end])) end++;
                if (Array.IndexOf(FutureVerbs, draft.Substring(7,end-7)) < 0) return null;
                return draft[0] + "'ll" + draft.Substring(6);
            }
            if (kind != 1) return null;
            string result = "I" + draft.Substring(1);
            if (PlainEnding(draft)) result += ".";
            return result == original || result.Length > Review.MaxLength ? null : result;
        }

        private void RefreshStyle()
        {
            if (styleButton == null) return;
            bool active = StyleActive;
            styleButton.Enabled = !Busy && heldSpeech == null && !Review.ReadOnly && !Review.UseSystemPasswordChar &&
                Review.PasswordChar == '\0' && (active || SuggestStyle(Review.Text) != null);
            styleButton.Text = active ? "Restore  F6" : "Style   F6";
            styleHint.Text = active ? "Style preview   ·   F6 restores your draft" :
                kind == 0 ? "Style shortens an opening “I will”" : "Style capitalizes “i will” and adds a period";
            styleHint.ForeColor = active ? Accent : Muted;
            if (styleButton.Enabled)
            {
                styleButton.FlatAppearance.BorderSize = active ? 1 : 0;
                styleButton.FlatAppearance.BorderColor = Accent;
                styleButton.BackColor = active ? Color.White : Pale;
                styleButton.ForeColor = Accent;
            }
        }

        private void DraftChanged()
        {
            // Drop the old snapshot even if a later edit recreates its exact text.
            if (preview != null && Review.Text != preview.After)
            {
                preview = null;
                if (Review.TextLength > 0) Say("Your edit is now the draft. The earlier preview is closed.", false);
            }
            RefreshInsert();
        }

        private void ToggleStyle()
        {
            if (styleButton == null || compact || Busy || heldSpeech != null || Review.ReadOnly ||
                Review.UseSystemPasswordChar || Review.PasswordChar != '\0') return;
            if (!InScope(Review) && !InScope(Body) && !InScope(Heading)) return;
            if (!Review.Focus() || !InScope(Review)) return;
            if (preview != null)
            {
                StyleDraft prior = preview;
                preview = null;
                if (Review.Text == prior.After)
                {
                    Review.Text = prior.Before;
                    Review.Select(prior.Start, prior.Count);
                    MarkReview();
                    Say("Original draft restored. No insertion was made.", false);
                }
                RefreshStyle();
                return;
            }
            string before = Review.Text;
            string after = SuggestStyle(before);
            if (after == null)
            {
                Say("No change suggested. F6 previews a short opening built around “I will”.", false);
                return;
            }
            preview = new StyleDraft {
                Before = before, After = after, Start = Review.SelectionStart, Count = Review.SelectionLength
            };
            Review.Text = after;
            Review.Select(Review.TextLength, 0);
            MarkReview();
            if (ink != null) ink.ReviewChange();
            Say("Review only. F6 restores the original. Editing the preview keeps your changes.", false);
        }
    }
}

import Foundation

/// The script behind the `page_type` agent tool. It lives here, away from the app, so the tests can
/// run it in a real web view.
public enum AgentFieldScript {
    /// The body of an async function that fills in the element `target` (a JavaScript expression):
    /// types into a text field, or chooses the option of a dropdown that `text` names.
    ///
    /// It returns `{ typed: true }`, `{ chose: "<the option's label>" }`, or `{ error: "<what to tell the agent>" }`.
    public static func fill(target: String, text: String, submit: Bool) -> String {
        let text = (try? JSONValue.string(text).data()).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return """
        const el = \(target), text = \(text);
        if (!el) return { error: "Couldn't find that field." };
        // Through the prototype's setter, so React and friends notice.
        const setValue = (type, value) => Object.getOwnPropertyDescriptor(type.prototype, 'value').set.call(el, value);
        let result = { typed: true }, fill;
        if (el instanceof HTMLSelectElement) {
          const tidy = s => s.trim().replace(/\\s+/g, ' '), same = s => tidy(s).toLowerCase() === tidy(text).toLowerCase();
          // Only what a person could pick: not a "Choose…" placeholder that's disabled.
          const options = [...el.options].filter(o => !o.disabled && !(o.parentElement instanceof HTMLOptGroupElement && o.parentElement.disabled));
          const option = options.find(o => same(o.label)) || options.find(o => same(o.value));
          if (!option) {
            const labels = options.slice(0, 300).map(o => '"' + tidy(o.label) + '"').join(', ');
            const more = options.length > 300 ? ', and ' + (options.length - 300) + ' more' : '';
            return { error: 'No option matches "' + text + '". ' + (labels ? 'The options are: ' + labels + more + '.' : 'It has no options to choose.') };
          }
          result = { chose: tidy(option.label) };
          fill = () => {
            setValue(HTMLSelectElement, option.value);
            // Two options can share a value; the setter picks the first.
            if (el.selectedIndex !== option.index) el.selectedIndex = option.index;
          };
        } else if (el instanceof HTMLTextAreaElement) {
          fill = () => setValue(HTMLTextAreaElement, text);
        } else if (el instanceof HTMLInputElement && !['button', 'checkbox', 'file', 'image', 'radio', 'reset', 'submit'].includes(el.type)) {
          fill = () => setValue(HTMLInputElement, text);
        } else if (el.isContentEditable && !(el instanceof HTMLInputElement)) {
          fill = () => { el.textContent = text; };
        } else {
          const name = '<' + el.tagName.toLowerCase() + (el instanceof HTMLInputElement ? ' type="' + el.type + '"' : '') + '>';
          return { error: "That's a " + name + ", not a field to type into or a dropdown to choose from. To press it, use page_click." };
        }
        el.scrollIntoView({block: 'center'});
        el.focus();
        fill();
        el.dispatchEvent(new Event('input', {bubbles: true}));
        el.dispatchEvent(new Event('change', {bubbles: true}));
        if (\(submit)) {
          el.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true}));
          if (el.form) el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
        }
        return result;
        """
    }
}

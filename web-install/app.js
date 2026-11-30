'use strict';
const base = new URL('./install.sh', location.href);
const command = "( umask 077; f=$(mktemp) || exit 1; trap 'rm -f \"$f\"' EXIT; wget -qO \"$f\" '" + base.href + "' && sh \"$f\" --prepare )";
document.getElementById('command').textContent = command;
document.getElementById('copy').addEventListener('click', async () => {
  const feedback = document.getElementById('feedback');
  try {
    await navigator.clipboard.writeText(command);
    feedback.textContent = 'تم النسخ. هاد فحص فقط، مو تثبيت.';
  } catch (_) {
    const selection = window.getSelection();
    const range = document.createRange();
    range.selectNodeContents(document.getElementById('command'));
    selection.removeAllRanges(); selection.addRange(range);
    feedback.textContent = 'اضغط مطوّلًا على الأمر المحدّد وانسخه.';
  }
});

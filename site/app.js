const screenshots = {
  services: 'Start or stop servers by project and compare their CPU and memory use.',
  project: 'Follow timestamped output from a whole project or filter logs by service.',
  ports: 'Find the process listening on a TCP port and open its localhost URL.',
  activity: 'Trace a busy Node process back to its parent app or project folder.',
  startup: 'Run supported Homebrew services once or choose which ones start at login.'
};

const preview = document.querySelector('#screen');
const controls = document.querySelectorAll('[data-view]');
for (const button of controls) {
  button.addEventListener('click', () => {
    const view = button.dataset.view;
    for (const other of controls) other.setAttribute('aria-pressed', String(other === button));
    preview.src = 'assets/' + view + '.png';
    preview.alt = screenshots[view];
    document.querySelector('#full').href = preview.src;
    document.querySelector('figcaption').textContent = screenshots[view];
  });
}

const commands = document.querySelector('#commands');
const copyButton = document.querySelector('#copy-button');
let reset;
copyButton.addEventListener('click', async () => {
  const label = copyButton.querySelector('span');
  clearTimeout(reset);
  try {
    await navigator.clipboard.writeText(commands.textContent);
    label.textContent = 'Copied';
  } catch {
    const range = document.createRange();
    range.selectNodeContents(commands);
    window.getSelection().removeAllRanges();
    window.getSelection().addRange(range);
    label.textContent = 'Press ⌘C';
  }
  reset = setTimeout(() => { label.textContent = 'Copy'; }, 2400);
});

const lines = document.querySelector('#waves');
for (let n = 0; n < 34; n++) {
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', 'M -50 ' + (25 + n * 8) + ' C 140 ' + (65 + n * 2) +
    ' 165 ' + (535 + n * 6) + ' 730 ' + (390 + n * 9) +
    ' S 1330 ' + (n * 5 - 58) + ' 1590 ' + (210 + n * 10));
  lines.append(path);
}

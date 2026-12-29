// Session-only comparison. Scores never enter a form or network request.
for (const panel of document.querySelectorAll('[data-comparison-ratings]')) {
  const preferences = panel.querySelectorAll('input[type=checkbox]');
  function update() {
    for (const group of panel.querySelectorAll('fieldset')) {
      const scores = Array.from(group.querySelectorAll('select'), field => Number(field.value)).filter(Boolean);
      group.querySelector('output').textContent = scores.length === 5
        ? 'Total: ' + scores.reduce((a,b) => a+b, 0) + ' / 25'
        : scores.length + ' of 5 rated';
    }
  }
  panel.addEventListener('change', event => {
    if (event.target.checked) {
      for (const other of preferences) if (other !== event.target) other.checked = false;
    }
    update();
  });
  panel.querySelector('button').addEventListener('click', () => {
    for (const field of panel.querySelectorAll('select')) field.value = '';
    for (const field of preferences) field.checked = false;
    update();
  });
  update();
}

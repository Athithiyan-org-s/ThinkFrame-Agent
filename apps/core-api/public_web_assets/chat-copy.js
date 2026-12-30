// Only the original encrypted bytes enter a named form field.
for (const input of document.querySelectorAll('[data-copy-upload]')) {
  const form = input.form;
  const secret = form.querySelector('input[type=password]');
  const output = form.querySelector('output');
  const button = form.querySelector('button[type=submit]');
  const header = new TextEncoder().encode('ThinkFrame private conversation v1\n');
  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (button.disabled) return;
    button.disabled = true;
    output.textContent = 'Checking the encrypted copy on this device…';
    const file = input.files[0];
    const password = new TextEncoder().encode(secret.value);
    secret.value = '';
    let clear;
    try {
      if (!file || file.size < 80 || file.size > 1048576) throw Error();
      const bytes = new Uint8Array(await file.arrayBuffer());
      if (!header.every((b,i) => b === bytes[i])) throw Error();
      const offset = header.length;
      const material = await crypto.subtle.importKey('raw',password,'PBKDF2',false,['deriveKey']);
      const key = await crypto.subtle.deriveKey({
        name:'PBKDF2',hash:'SHA-256',iterations:600000,salt:bytes.slice(offset,offset+16)
      },material,{name:'AES-GCM',length:256},false,['decrypt']);
      clear = new Uint8Array(await crypto.subtle.decrypt({
        name:'AES-GCM',iv:bytes.slice(offset+16,offset+28),additionalData:header
      },key,bytes.subarray(offset+28)));
      const data = JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(clear));
      if (data.actor !== form.elements.actor.value || data.workspace !== input.dataset.copyUpload ||
          !Array.isArray(data.turns) || !data.turns.length || data.turns.length > 100 ||
          !form.elements.confirm.checked || input.files[0] !== file) throw Error();
      let binary = '';
      for (let i=0;i<bytes.length;i+=8192) binary += String.fromCharCode(...bytes.subarray(i,i+8192));
      const field = document.createElement('input');
      field.type = 'hidden';
      field.name = 'ciphertext';
      field.value = btoa(binary);
      form.append(field);
      try {
        output.textContent = 'Saving encrypted copy…';
        form.submit();
      } finally {
        field.remove();
      }
    } catch {
      output.textContent = 'Check the file, passphrase, account, workspace and consent. Use a secure browser connection.';
    } finally {
      clear?.fill(0);
      password.fill(0);
      button.disabled = false;
    }
  });
}

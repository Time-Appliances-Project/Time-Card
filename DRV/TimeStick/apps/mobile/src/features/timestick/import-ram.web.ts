export async function chooseRAMPackage(): Promise<string | null> {
  return new Promise((resolve, reject) => {
    const input = document.createElement('input'); input.type = 'file'; input.accept = '.json,application/json,text/plain';
    input.addEventListener('cancel', () => resolve(null), { once: true });
    input.addEventListener('change', () => {
      const file = input.files?.[0]; if (!file) { resolve(null); return; }
      if (file.size > 110_000) { reject(new Error('RAM firmware package exceeds the size limit.')); return; }
      void file.text().then(resolve, reject);
    }, { once: true });
    input.click();
  });
}

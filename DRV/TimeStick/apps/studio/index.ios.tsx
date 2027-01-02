import { createRoot } from 'react-dom/client';
import Device from '@/app/timestick';

// No account provider, community routes or desktop network adapter tools on iOS.
createRoot(document.getElementById('root')!).render(<Device />);

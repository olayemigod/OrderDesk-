import { SafeAreaProvider, initialWindowMetrics } from 'react-native-safe-area-context';
import ProvisionedApp from './src/ProvisionedApp';
import { AppearanceProvider } from './src/theme/AppearanceContext';

export default function App() {
  return (
    <SafeAreaProvider initialMetrics={initialWindowMetrics}>
      <AppearanceProvider>
        <ProvisionedApp />
      </AppearanceProvider>
    </SafeAreaProvider>
  );
}

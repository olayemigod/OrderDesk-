import { useEffect, useState } from 'react';
import { ActivityIndicator, Pressable, StyleSheet, View } from 'react-native';

import { SellerTrayText as Text } from './SellerTrayText';
import { supabase } from '../lib/supabase';
import { type MerchantRole } from '../data/businessRepository';
import { canViewCommercialBilling, parseCommercialBillingResponse, type CommercialBillingRow } from '../domain/commercialBillingPresentation';
import { useSellerTrayAppearance } from '../theme/AppearanceContext';

type Props = { tenantId: string; role: MerchantRole };
type Result = { context: string; refresh: number; rows: CommercialBillingRow[] | null };

export function CommercialBillingSummary({ tenantId, role }: Props) {
  const { dark } = useSellerTrayAppearance();
  const allowed = canViewCommercialBilling(role);
  const context = tenantId + ':' + role;
  const [refresh, setRefresh] = useState(0);
  const [result, setResult] = useState<Result | null>(null);
  const current = result?.context === context && result.refresh === refresh ? result : null;

  useEffect(() => {
    if (!allowed) return;
    let currentRequest = true;
    void (async () => {
      try {
        const { data, error } = await supabase.functions.invoke('commercial-billing', {
          body: { action: 'center', tenantId },
        });
        if (error) throw error;
        const rows = parseCommercialBillingResponse(data, tenantId, role);
        if (currentRequest) setResult({ context, refresh, rows });
      } catch {
        if (currentRequest) setResult({ context, refresh, rows: null });
      }
    })();
    return () => { currentRequest = false; };
  }, [allowed, context, refresh, role, tenantId]);

  if (!allowed) return null;
  return (
    <View style={[styles.card, dark && styles.darkCard]}>
      <View style={styles.header}>
        <View style={styles.titleCopy}>
          <Text style={[styles.eyebrow, dark && styles.darkBody]}>COMMERCIAL BILLING</Text>
          <Text style={[styles.title, dark && styles.darkTitle]}>Purchase balance</Text>
        </View>
        <Pressable accessibilityRole="button" accessibilityLabel="Refresh commercial billing" onPress={() => setRefresh((value) => value + 1)} style={styles.refresh}>
          <Text style={[styles.refreshText, dark && styles.darkTitle]}>Refresh</Text>
        </Pressable>
      </View>
      {!current ? <ActivityIndicator accessibilityLabel="Loading commercial billing" /> : current.rows === null ? (
        <Text style={[styles.body, dark && styles.darkBody]}>Billing details could not be verified. Refresh and try again.</Text>
      ) : current.rows.length === 0 ? (
        <Text style={[styles.body, dark && styles.darkBody]}>No current commercial purchase to display.</Text>
      ) : current.rows.map((row) => (
        <View key={row.key} style={[styles.row, dark && styles.darkRow]}>
          <Text style={[styles.title, dark && styles.darkTitle]}>{row.scopeLabel}</Text>
          <Text style={[styles.body, dark && styles.darkBody]}>{row.orderReference}</Text>
          <Text style={[styles.amount, dark && styles.darkTitle]}>{formatMoney(row.outstandingAmount, row.currency)} outstanding</Text>
          {row.provisionalUntil ? (
            <Text style={[styles.body, dark && styles.darkBody]}>Provisional entitlement period ends {formatDate(row.provisionalUntil)}.</Text>
          ) : null}
        </View>
      ))}
      <Text style={[styles.body, dark && styles.darkBody]}>Billing information is read-only. Operational access is shown separately in Subscription.</Text>
    </View>
  );
}

function formatMoney(value: number, currency: string) {
  try { return new Intl.NumberFormat('en-NG', { style: 'currency', currency, maximumFractionDigits: 2 }).format(value); }
  catch { return currency + ' ' + value.toFixed(2); }
}

function formatDate(value: string) {
  return new Intl.DateTimeFormat('en-NG', { day: '2-digit', month: 'short', year: 'numeric' }).format(new Date(value));
}

const styles = StyleSheet.create({
  card: { backgroundColor: '#FFFFFF', borderRadius: 18, borderWidth: 1, borderColor: '#E4E7EC', padding: 15, gap: 10 },
  header: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', gap: 10 },
  titleCopy: { flex: 1 },
  eyebrow: { color: '#667085', fontSize: 12, fontWeight: '900', letterSpacing: 1.1 },
  title: { color: '#102A43', fontSize: 15, fontWeight: '900' },
  body: { color: '#667085', fontSize: 13, lineHeight: 20 },
  amount: { color: '#102A43', fontSize: 17, fontWeight: '900' },
  refresh: { minHeight: 44, justifyContent: 'center', paddingHorizontal: 8 },
  refreshText: { color: '#027A48', fontSize: 13, fontWeight: '800' },
  row: { backgroundColor: '#F8FAFC', borderRadius: 12, padding: 11, gap: 4 },
  darkCard: { backgroundColor: '#102A43', borderColor: '#344054' },
  darkRow: { backgroundColor: '#162F46' },
  darkTitle: { color: '#F8FAFC' },
  darkBody: { color: '#D0D5DD' },
});

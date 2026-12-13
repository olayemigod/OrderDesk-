import { Ionicons } from '@expo/vector-icons';
import { ActivityIndicator, Alert, Pressable, StyleSheet, Text, View } from 'react-native';

import type { OfflinePosSale } from '../data/offlineSalesRepository';
import { sellerTrayTheme as theme } from '../theme/sellerTrayTheme';
import { useSellerTrayAppearance } from '../theme/AppearanceContext';

type Props = { sales: OfflinePosSale[]; syncing: boolean; onSync: () => Promise<void>; onDiscard: (clientReference: string) => Promise<void>; onClose: () => void };

export function SyncStatusWorkspace({ sales, syncing, onSync, onDiscard, onClose }: Props) {
  const dark = useSellerTrayAppearance().dark;
  const pending = sales.filter((sale) => sale.status === 'pending' || sale.status === 'syncing').length;
  const needsReview = sales.filter((sale) => sale.status === 'needs_review').length;
  const failed = sales.filter((sale) => sale.status === 'failed').length;
  const synced = sales.filter((sale) => sale.status === 'synced').length;

  function canDiscard(sale: OfflinePosSale) {
    return sale.completionIntent === 'draft' && sale.status !== 'syncing' && sale.status !== 'synced' && sale.attempts === 0;
  }

  function reviewOrDiscard(sale: OfflinePosSale) {
    if (!canDiscard(sale)) {
      Alert.alert('Sale must be reconciled', 'This sale has payment intent or an earlier sync attempt. Keep its record and review the conflict or sync again when access and connectivity allow. Payment and stock history must remain complete.');
      return;
    }
    Alert.alert('Discard held sale?', 'This removes the device copy of an unattempted held draft.', [
      { text: 'Keep sale', style: 'cancel' },
      { text: 'Discard', style: 'destructive', onPress: () => {
        void onDiscard(sale.clientReference).catch(error => Alert.alert('Sale kept', error instanceof Error ? error.message : 'Review this sale before discarding.'));
      } },
    ]);
  }

  return <View style={styles.stack}>
    <View style={styles.topRow}><Pressable onPress={onClose} style={[styles.backButton, dark && darkStyles.card]}><Ionicons name="arrow-back" size={19} color={dark ? theme.colors.cloud : theme.colors.navy} /></Pressable><View><Text style={[styles.eyebrow, dark && darkStyles.body]}>SYNC STATUS</Text><Text style={[styles.title, dark && darkStyles.title]}>Offline sales</Text></View></View>
    <View style={styles.safetyCard}><Ionicons name="shield-checkmark-outline" size={22} color={theme.colors.greenDark} /><Text style={styles.safetyText}>Offline sales keep their original customer, Branch, unit, prices and payment evidence. Reconnect to reconcile through SellerTray. Synced means the record reached SellerTray, not that every payment is verified. Conflicts stop for review.</Text></View>
    <View style={styles.metrics}><Metric label="Waiting" value={pending} dark={dark} /><Metric label="Needs review" value={needsReview} dark={dark} /><Metric label="Failed" value={failed} dark={dark} /><Metric label="Synced" value={synced} dark={dark} /></View>
    <Pressable disabled={syncing || pending + failed === 0} onPress={() => void onSync()} style={[styles.syncButton, (syncing || pending + failed === 0) && styles.disabled]}>{syncing ? <ActivityIndicator color={theme.colors.white} /> : <Ionicons name="sync-outline" size={19} color={theme.colors.white} />}<Text style={styles.syncText}>{syncing ? 'Syncing sales…' : 'Sync now'}</Text></Pressable>
    {!sales.length ? <View style={[styles.empty, dark && darkStyles.card]}><Ionicons name="cloud-done-outline" size={30} color={theme.colors.greenDark} /><Text style={[styles.saleTitle, dark && darkStyles.title]}>Nothing waiting to sync</Text><Text style={[styles.body, dark && darkStyles.body]}>Offline sales will appear here when SellerTray cannot reach the server.</Text></View> : <View style={styles.list}>{sales.map((sale) => <View key={sale.clientReference} style={[styles.saleCard, dark && darkStyles.card]}><View style={styles.saleHead}><View style={styles.flex}><Text style={[styles.saleTitle, dark && darkStyles.title]}>{formatMoney(sale.total, sale.currency)}</Text><Text style={[styles.meta, dark && darkStyles.body]}>{sale.branchName} · {formatDate(sale.createdAt)}</Text></View><Status status={sale.status} /></View><Text style={[styles.customer, dark && darkStyles.title]}>{sale.customerName || sale.customerPhone || 'Walk-in Customer'}</Text><Text style={[styles.lines, dark && darkStyles.body]}>{sale.lines.map((line) => `${formatQty(line.quantity)} ${line.uomName} ${line.productName} @ ${formatMoney(line.sellingPrice, sale.currency)}`).join(' · ')}</Text><Text style={[styles.mode, dark && darkStyles.body]}>{offlineIntentLabel(sale)}</Text>{sale.lastError ? <Text style={styles.error}>{sale.lastError}</Text> : null}<View style={styles.foot}><Text style={[styles.meta, dark && darkStyles.body]}>Ref {sale.clientReference.slice(0, 8)} · {sale.attempts} attempt{sale.attempts === 1 ? '' : 's'}</Text>{sale.status !== 'synced' ? <Pressable onPress={() => reviewOrDiscard(sale)}><Text style={canDiscard(sale) ? styles.discard : styles.reviewText}> {canDiscard(sale) ? 'Discard' : 'Review'} </Text></Pressable> : null}</View></View>)}</View>}
  </View>;
}

// These labels describe captured intent, not authoritative settlement.
export function offlineIntentLabel(sale: OfflinePosSale): string {
  if (sale.completionIntent === 'draft') return 'Held draft · not completed';
  if (sale.completionIntent === 'cash') return 'Cash recorded offline';
  if (sale.completionIntent === 'bank') return 'Bank transfer evidence recorded · check payment status';
  const plan = sale.paymentPlan;
  if (!plan) return 'Payment details need review';
  if (plan.payLater) return 'Pay later · full balance recorded as outstanding';
  const amount = plan.allocations.reduce((sum, allocation) => sum + allocation.amount, 0);
  const methods = [...new Set(plan.allocations.map(allocation =>
    allocation.methodSnapshot.methodType === 'cash' ? 'Cash' :
    allocation.methodSnapshot.methodType === 'bank_transfer' ? 'Bank transfer' : 'Card / terminal'))];
  const terms = amount < sale.total - 0.005 ? 'Partial payment' : plan.allocations.length > 1 ? 'Split payment' : 'Payment';
  const verification = plan.allocations.some(allocation => !allocation.confirmNow) ? ' · check payment verification' : '';
  return terms + ' · ' + (methods.join(' + ') || 'details need review') + verification;
}

function Metric({ label, value, dark }: { label: string; value: number; dark: boolean }) { return <View style={[styles.metric, dark && darkStyles.card]}><Text style={[styles.metricValue, dark && darkStyles.title]}>{value}</Text><Text style={[styles.meta, dark && darkStyles.body]}>{label}</Text></View>; }
function Status({ status }: { status: OfflinePosSale['status'] }) { const label = status === 'pending' ? 'Waiting' : status === 'syncing' ? 'Syncing' : status === 'needs_review' ? 'Needs review' : status === 'failed' ? 'Failed' : 'Synced'; return <View style={[styles.status, status === 'synced' ? styles.good : status === 'needs_review' || status === 'failed' ? styles.bad : styles.waiting]}><Text style={styles.statusText}>{label}</Text></View>; }
function formatMoney(value: number, currency: string) { try { return new Intl.NumberFormat('en-NG', { style: 'currency', currency, maximumFractionDigits: 2 }).format(value); } catch { return `${currency} ${value.toFixed(2)}`; } }
function formatDate(value: string) { const date = new Date(value); return Number.isNaN(date.getTime()) ? 'Saved earlier' : new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium', timeStyle: 'short' }).format(date); }
function formatQty(value: number) { return Number.isInteger(value) ? String(value) : String(Number(value.toFixed(3))); }

const styles = StyleSheet.create({ stack: { gap: 14 }, topRow: { flexDirection: 'row', alignItems: 'center', gap: 10 }, backButton: { width: 42, height: 42, borderRadius: 13, borderWidth: 1, borderColor: theme.colors.border, backgroundColor: theme.colors.white, alignItems: 'center', justifyContent: 'center' }, eyebrow: { color: theme.colors.muted, fontSize: 10, fontWeight: '900', letterSpacing: 1 }, title: { color: theme.colors.navy, fontSize: 25, fontWeight: '900' }, safetyCard: { borderRadius: theme.radius.md, borderWidth: 1, borderColor: '#ABEFC6', backgroundColor: theme.colors.mintSoft, padding: 12, flexDirection: 'row', gap: 9 }, safetyText: { flex: 1, color: theme.colors.slate, fontSize: 11, lineHeight: 17 }, metrics: { flexDirection: 'row', flexWrap: 'wrap', gap: 7 }, metric: { minWidth: '22%', flexGrow: 1, borderRadius: theme.radius.md, borderWidth: 1, borderColor: theme.colors.border, backgroundColor: theme.colors.white, padding: 10 }, metricValue: { color: theme.colors.navy, fontSize: 18, fontWeight: '900' }, syncButton: { minHeight: 48, borderRadius: 14, backgroundColor: theme.colors.green, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 7 }, syncText: { color: theme.colors.white, fontSize: 13, fontWeight: '900' }, disabled: { opacity: .45 }, list: { gap: 9 }, saleCard: { borderRadius: theme.radius.md, borderWidth: 1, borderColor: theme.colors.border, backgroundColor: theme.colors.white, padding: 12, gap: 7 }, saleHead: { flexDirection: 'row', gap: 8 }, flex: { flex: 1 }, saleTitle: { color: theme.colors.navy, fontSize: 15, fontWeight: '900' }, meta: { color: theme.colors.muted, fontSize: 10 }, customer: { color: theme.colors.navy, fontSize: 11, fontWeight: '900' }, lines: { color: theme.colors.slate, fontSize: 11, lineHeight: 17 }, mode: { color: theme.colors.slate, fontSize: 10, fontWeight: '800' }, error: { color: theme.colors.danger, fontSize: 11 }, foot: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 8 }, discard: { color: theme.colors.danger, fontSize: 11, fontWeight: '900' }, reviewText: { color: theme.colors.greenDark, fontSize: 11, fontWeight: '900' }, status: { borderRadius: 999, paddingHorizontal: 8, paddingVertical: 4 }, statusText: { fontSize: 9.5, fontWeight: '900', color: theme.colors.navy }, good: { backgroundColor: theme.colors.mintSoft }, waiting: { backgroundColor: theme.colors.infoSoft }, bad: { backgroundColor: theme.colors.dangerSoft }, empty: { minHeight: 130, borderRadius: theme.radius.lg, borderWidth: 1, borderColor: theme.colors.border, backgroundColor: theme.colors.white, padding: 18, alignItems: 'center', justifyContent: 'center', gap: 7 }, body: { color: theme.colors.slate, fontSize: 11, textAlign: 'center' } });
const darkStyles = StyleSheet.create({ card: { backgroundColor: theme.colors.navy, borderColor: '#344054' }, title: { color: theme.colors.cloud }, body: { color: '#D0D5DD' } });

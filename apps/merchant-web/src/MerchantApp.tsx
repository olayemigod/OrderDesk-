import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import type { Session } from '@supabase/supabase-js';
import AiInsights from './AiInsights';
import BusinessExpensesManagement from './BusinessExpensesManagement';
import CashShiftsManagement from './CashShiftsManagement';
import CommercialAgreementsManagement from './CommercialAgreementsManagement';
import CustomersManagement from './CustomersManagement';
import DashboardOverview from './DashboardOverview';
import InventoryManagement from './InventoryManagement';
import IncomingBusinessInvitations, { pendingInvitationIdFromBrowser } from './IncomingBusinessInvitations';
import ManagementPage from './ManagementPage';
import MerchantNotificationsManagement from './MerchantNotificationsManagement';
import OrdersManagement from './OrdersManagement';
import PaymentsManagement from './PaymentsManagement';
import PurchasingManagement from './PurchasingManagement';
import ReportCenter from './ReportCenter';
import ReturnsManagement from './ReturnsManagement';
import SalesManagement from './SalesManagement';
import SellerTrayBillingManagement from './SellerTrayBillingManagement';
import SetupSchedulingManagement from './SetupSchedulingManagement';
import WhatsAppManagement from './WhatsAppManagement';
import type { MerchantHandoffTarget } from './merchantHandoff';
import { BUSINESS_PROFILE_UPDATED_EVENT, type BusinessProfileUpdatedDetail } from './businessProfileEvents';
import { readMerchantPageFromLocation, rememberMerchantPage, resolveMerchantPage, syncMerchantPageUrl } from './merchantRouteState';
import { SellerTrayBrand, SellerTrayMark, NavIcon, ShellIcon } from './merchantShell';
import { SellerTraySelect } from './SellerTrayElements';
import { AVAILABLE_MERCHANT_PORTAL_NAVIGATION, MERCHANT_PORTAL_SECTIONS, type MerchantPortalPage, type MerchantPortalSection } from './portalNavigation';
import { errorMessage, supabase } from './supabase';
import { branchAccessLabel, branchRecoveryLabel, useCurrentBranchAccess } from './currentBranchAccess';
import { guardCommercialRoute, projectMerchantOnboarding, type MerchantOnboardingGuidance } from './merchantOnboardingGuidance';

type MerchantRole = 'owner' | 'manager' | 'staff';
type ManagementRole = 'owner' | 'manager';
type Page = MerchantPortalPage;
type Business = { id: string; name: string; merchantCode: string; role: MerchantRole; currency: string; subscriptionStatus: string; whatsappConnectionStatus: string };
type BusinessIdentity = { name: string; logoUrl: string; currency: string };
type Branch = { id: string; code: string; name: string; isDefault: boolean };

const MANAGEMENT_ROLES: MerchantRole[] = ['owner', 'manager'];
const NAV = AVAILABLE_MERCHANT_PORTAL_NAVIGATION;
const COMMERCIAL_JOURNEY_PAGES: Page[] = ['agreements','sellertray_billing','setup'];

type MerchantAppProps = { handoffTarget?: MerchantHandoffTarget | null };

export default function MerchantApp({ handoffTarget = null }: MerchantAppProps) {
  const [booting, setBooting] = useState(true);
  const [session, setSession] = useState<Session | null>(null);
  const [businesses, setBusinesses] = useState<Business[]>([]);
  const [businessIdentity, setBusinessIdentity] = useState<BusinessIdentity | null>(null);
  const [businessId, setBusinessId] = useState(handoffTarget?.businessId ?? '');
  const [branches, setBranches] = useState<Branch[]>([]);
  const [branchId, setBranchId] = useState('');
  const [page, setPage] = useState<Page>(handoffTarget?.page ?? readMerchantPageFromLocation() ?? 'overview');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [unreadCount, setUnreadCount] = useState(0);
  const workspaceRequestRef = useRef(0);
  const handoffRestorationPending = useRef(Boolean(handoffTarget));
  const notificationScope = useRef('');
  const notificationRequest = useRef(0);
  const [dark, setDark] = useState(() => localStorage.getItem('sellertray.merchant.theme') === 'dark');
  const [navOpen, setNavOpen] = useState(false);
  const [collapsedSections, setCollapsedSections] = useState<Set<MerchantPortalSection>>(() => new Set());

  useEffect(() => {
    let mounted = true;
    void supabase.auth.getSession().then(({ data }) => { if (mounted) { setSession(data.session); setBooting(false); } });
    const { data } = supabase.auth.onAuthStateChange((_event, next) => { setSession(next); if (!next) { workspaceRequestRef.current += 1; setBusinesses([]); setBusinessId(''); setBusinessIdentity(null); setBranches([]); setBranchId(''); setUnreadCount(0); } });
    return () => { mounted = false; data.subscription.unsubscribe(); };
  }, []);
  useEffect(() => { document.documentElement.dataset.theme = dark ? 'dark' : 'light'; localStorage.setItem('sellertray.merchant.theme', dark ? 'dark' : 'light'); }, [dark]);
  useEffect(() => { if (session) void loadBusinesses(); }, [session?.access_token]);
  useEffect(() => {
    if (!businessId) { workspaceRequestRef.current += 1; setBusinessIdentity(null); setUnreadCount(0); return; }
    workspaceRequestRef.current += 1;
    setBusinessIdentity(null);
    setBranches([]);
    setBranchId('');
    const restored = handoffRestorationPending.current && handoffTarget?.businessId === businessId
      ? handoffTarget.page
      : resolveMerchantPage(businessId);
    handoffRestorationPending.current = false;
    setPage(restored);
    syncMerchantPageUrl(businessId, restored, 'replace');
    void loadWorkspace(businessId);
  }, [businessId]);
  useEffect(() => {
    const onPopState = () => {
      if (!businessId) return;
      const restored = resolveMerchantPage(businessId);
      setPage(restored);
      rememberMerchantPage(businessId, restored);
      if (!readMerchantPageFromLocation()) syncMerchantPageUrl(businessId, restored, 'replace');
      setNavOpen(false);
    };
    window.addEventListener('popstate', onPopState);
    return () => window.removeEventListener('popstate', onPopState);
  }, [businessId]);
  useEffect(() => {
    const onBusinessProfileUpdated = (event: Event) => {
      const detail = (event as CustomEvent<BusinessProfileUpdatedDetail>).detail;
      if (!detail || detail.tenantId !== businessId) return;
      applyBusinessIdentity(detail.tenantId, detail);
    };
    window.addEventListener(BUSINESS_PROFILE_UPDATED_EVENT, onBusinessProfileUpdated);
    return () => window.removeEventListener(BUSINESS_PROFILE_UPDATED_EVENT, onBusinessProfileUpdated);
  }, [businessId]);
  useEffect(() => {
    if (!navOpen) return;
    const closeOnEscape = (event: KeyboardEvent) => { if (event.key === 'Escape') setNavOpen(false); };
    window.addEventListener('keydown', closeOnEscape);
    return () => window.removeEventListener('keydown', closeOnEscape);
  }, [navOpen]);

  const managementBusinesses = useMemo(() => businesses.filter((row) => MANAGEMENT_ROLES.includes(row.role)), [businesses]);
  const pendingInvitationId = pendingInvitationIdFromBrowser();
  const business = managementBusinesses.find((row) => row.id === businessId) ?? null;
  const branch = branches.find((row) => row.id === branchId) ?? null;
  const branchAccess = useCurrentBranchAccess(business?.id ?? '',branch?.id ?? '',session?.user.id ?? '');
  const onboardingScope = business?.id && session?.user.id ? business.id + ':' + session.user.id : '';
  const onboardingScopeRef = useRef('');
  onboardingScopeRef.current = onboardingScope;
  const onboardingRequest = useRef(0);
  const [onboarding, setOnboarding] = useState<{ scope: string; status: 'loading' | 'ready' | 'error'; guidance: MerchantOnboardingGuidance | null } | null>(null);
  const currentOnboarding = onboarding?.scope === onboardingScope ? onboarding : null;
  const onboardingGuidance = currentOnboarding?.guidance ?? null;
  const agreementFirst = onboardingGuidance?.requireAgreementFirst === true;
  const loadOnboarding = useCallback(async (tenantId: string, scope: string) => {
    if (!tenantId || !scope || onboardingScopeRef.current !== scope) return null;
    const requestId = ++onboardingRequest.current;
    setOnboarding((previous) => ({ scope, status: 'loading', guidance: previous?.scope === scope ? previous.guidance : null }));
    try {
      const { data, error: rpcError } = await supabase.rpc('get_sellertray_onboarding_state', { p_tenant_id: tenantId });
      if (rpcError) throw rpcError;
      const guidance = projectMerchantOnboarding(data, tenantId);
      if (!guidance) throw new Error('Onboarding status unavailable');
      if (onboardingScopeRef.current !== scope || requestId !== onboardingRequest.current) return null;
      setOnboarding({ scope, status: 'ready', guidance });
      return guidance;
    } catch {
      if (onboardingScopeRef.current === scope && requestId === onboardingRequest.current) {
        setOnboarding({ scope, status: 'error', guidance: null });
      }
      return null;
    }
  }, []);
  useEffect(() => {
    if (!onboardingScope || !businessId) { setOnboarding(null); return; }
    void loadOnboarding(businessId, onboardingScope);
    return () => { onboardingRequest.current += 1; };
  }, [businessId, onboardingScope, loadOnboarding]);
  // Direct links, restored routes, and browser Back/Forward obey the same
  // first-purchase prerequisite after the current Business read model resolves.
  useEffect(() => {
    const guarded = guardCommercialRoute(page, onboardingGuidance);
    if (!businessId || guarded === page) return;
    setPage(guarded);
    syncMerchantPageUrl(businessId, guarded, 'replace');
  }, [page, businessId, onboardingGuidance]);

  async function loadBusinesses() {
    setLoading(true); setError(null);
    try {
      const { data, error: rpcError } = await supabase.rpc('sellertray_list_businesses_for_current_user');
      if (rpcError) throw rpcError;
      const next = ((data ?? []) as Array<Record<string, unknown>>).map((row) => ({ id: String(row.id ?? ''), name: String(row.name ?? 'SellerTray business'), merchantCode: String(row.merchant_code ?? ''), role: merchantRole(row.role), currency: String(row.currency ?? 'NGN'), subscriptionStatus: String(row.subscription_status ?? 'unknown'), whatsappConnectionStatus: String(row.whatsapp_connection_status ?? 'not_connected') } satisfies Business));
      setBusinesses(next);
      const manageable = next.filter((row) => MANAGEMENT_ROLES.includes(row.role));
      if (handoffTarget?.businessId && !manageable.some((row) => row.id === handoffTarget.businessId)) {
        setBusinessId('');
        setError('This SellerTray continuation is no longer authorized for the selected Business. Return to SellerTray mobile and try again.');
        return;
      }
      setBusinessId((current) => manageable.some((row) => row.id === current) ? current : manageable[0]?.id ?? '');
    } catch (cause) { setError(errorMessage(cause, 'Unable to load your SellerTray businesses.')); } finally { setLoading(false); }
  }

  async function loadWorkspace(tenantId: string) {
    const requestId = ++workspaceRequestRef.current;
    setLoading(true); setError(null);
    try {
      const [branchResult, profileResult] = await Promise.all([
        supabase.rpc('get_sellertray_accessible_branches', { p_tenant_id: tenantId }),
        supabase.rpc('get_sellertray_business_profile', { p_tenant_id: tenantId }),
      ]);
      if (requestId !== workspaceRequestRef.current) return;
      if (branchResult.error) throw branchResult.error;
      const nextBranches = ((branchResult.data ?? []) as Array<Record<string, unknown>>).map((row) => ({ id: String(row.id ?? ''), code: String(row.code ?? ''), name: String(row.name ?? 'Branch'), isDefault: row.is_default === true } satisfies Branch));
      const chosen = nextBranches.find((row) => row.id === branchId)?.id ?? nextBranches.find((row) => row.isDefault)?.id ?? nextBranches[0]?.id ?? '';
      if (!profileResult.error) {
        const profileRow = Array.isArray(profileResult.data) ? profileResult.data[0] : profileResult.data;
        applyBusinessIdentity(tenantId, parseBusinessIdentity(profileRow));
      }
      // Profile read failures must not prevent authorised Branch management.
      setBranches(nextBranches); setBranchId(chosen);
    } catch (cause) {
      if (requestId === workspaceRequestRef.current) setError(errorMessage(cause, 'Unable to load SellerTray management data.'));
    } finally {
      if (requestId === workspaceRequestRef.current) setLoading(false);
    }
  }
  function applyBusinessIdentity(tenantId: string, identity: BusinessIdentity) {
    setBusinessIdentity(identity);
    setBusinesses((previous) => previous.map((row) => row.id === tenantId
      ? { ...row, name: identity.name || row.name, currency: identity.currency || row.currency }
      : row));
  }

  const loadUnreadCount = useCallback(async (tenantId: string) => {
    if (notificationScope.current !== tenantId) return;
    const revision = ++notificationRequest.current;
    try {
      const { data, error: rpcError } = await supabase.rpc('sellertray_merchant_unread_notification_count', { p_tenant_id: tenantId });
      if (rpcError) throw rpcError;
      if (notificationScope.current !== tenantId || notificationRequest.current !== revision) return;
      const count = Number(data ?? 0);
      setUnreadCount(Number.isFinite(count) && count > 0 ? Math.floor(count) : 0);
    } catch (cause) {
      if (notificationScope.current === tenantId && notificationRequest.current === revision) setError(errorMessage(cause, 'Unable to load SellerTray notification status.'));
    }
  }, []);

  useEffect(() => {
    notificationScope.current = businessId;
    setUnreadCount(0);
    if (!businessId) return;
    const refreshCount = () => { void loadUnreadCount(businessId); };
    refreshCount();
    const channel = supabase.channel(`merchant-web-notification-count-${businessId}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'merchant_notifications', filter: `tenant_id=eq.${businessId}` }, refreshCount)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'merchant_notification_reads', filter: `tenant_id=eq.${businessId}` }, refreshCount)
      .subscribe((status) => { if (status === 'SUBSCRIBED') refreshCount(); });
    const interval = window.setInterval(refreshCount, 60000);
    window.addEventListener('focus', refreshCount);
    return () => {
      notificationScope.current = '';
      notificationRequest.current += 1;
      window.clearInterval(interval);
      window.removeEventListener('focus', refreshCount);
      void supabase.removeChannel(channel);
    };
  }, [businessId, loadUnreadCount]);

  async function refresh() { branchAccess.refresh(); if (businessId) await Promise.all([loadWorkspace(businessId), loadUnreadCount(businessId), loadOnboarding(businessId, onboardingScope)]); }
  async function signOut() { await supabase.auth.signOut(); }
  function navigate(next: Page, guidance = onboardingGuidance) {
    next = guardCommercialRoute(next, guidance);
    setPage(next); if (businessId) syncMerchantPageUrl(businessId, next, 'push'); setNavOpen(false);
  }
  async function continueToBilling() {
    const scope = onboardingScope;
    const guidance = await loadOnboarding(businessId, scope);
    if (onboardingScopeRef.current !== scope) return;
    if (!guidance) { setError('Unable to verify the current commercial onboarding step. Refresh and try again.'); return; }
    navigate('sellertray_billing', guidance);
  }
  function openBranchPage(next: Page, nextBranchId: string) { setBranchId(nextBranchId); navigate(next); }
  function toggleSection(section: MerchantPortalSection) { setCollapsedSections((current) => { const next = new Set(current); if (next.has(section)) next.delete(section); else next.add(section); return next; }); }

  if (booting) return <Status title="Opening SellerTray" body="Checking your merchant session." />;
  if (!session) return <Status title="Session ended" body="Sign in again to access SellerTray Merchant Web." />;
  if (loading && businesses.length === 0) return <Status title="Opening your business" body="Loading SellerTray management." />;
  if (businesses.length > 0 && managementBusinesses.length === 0) return pendingInvitationId
    ? <Status title="Review your Business invitation" body="Your existing Cashier access remains unchanged until you accept another Business invitation." action={<div className="page-stack"><IncomingBusinessInvitations onMembershipChanged={loadBusinesses} /><button className="secondary-button" onClick={() => void signOut()}>Sign out</button></div>} />
    : <Status title="Use SellerTray mobile for daily operations" body="Merchant Web management is available to business Owners and Managers. Staff access remains available in the SellerTray mobile app for permitted Branch operations." action={<button className="secondary-button" onClick={() => void signOut()}>Sign out</button>} />;
  if (!business) return pendingInvitationId
    ? <Status title="Review your Business invitation" body={error || 'Accept the invitation below to add the Business to this same SellerTray account.'} action={<div className="page-stack"><IncomingBusinessInvitations onMembershipChanged={loadBusinesses} /><button className="secondary-button" onClick={() => void signOut()}>Sign out</button></div>} />
    : <Status title="No management workspace" body={error || 'No Owner or Manager business is available for this account.'} action={<button className="secondary-button" onClick={() => void signOut()}>Sign out</button>} />;

  const displayBusinessName = businessIdentity?.name || business.name;
  const managementRole = business.role as ManagementRole;
  const currentNav = NAV.find((item) => item.id === page);
  const currentPageLabel = page === 'notifications' ? 'Notifications' : currentNav?.label ?? 'Dashboard';
  const commercialNavigationPending = COMMERCIAL_JOURNEY_PAGES.includes(page) && page !== 'agreements' && (!currentOnboarding || currentOnboarding.status === 'loading' || agreementFirst);
  const managementPage = page === 'products' || page === 'categories' || page === 'units' || page === 'suppliers' || page === 'branches' || page === 'team' || page === 'devices' || page === 'feedback' || page === 'settings';

  return <div className={navOpen ? 'app-shell nav-open' : 'app-shell'}>
    <button className="nav-backdrop" aria-label="Close navigation" onClick={() => setNavOpen(false)} />
    <aside className="sidebar" id="merchant-navigation">
      <div className="sidebar-brand-row"><SellerTrayBrand /><button className="sidebar-close" type="button" aria-label="Close navigation" onClick={() => setNavOpen(false)}><ShellIcon name="close" /></button></div>
      <nav className="side-nav" aria-label="SellerTray management">
        {MERCHANT_PORTAL_SECTIONS.map((section) => {
          const items = NAV.filter((item) => item.section === section);
          if (!items.length) return null;
          if (section === 'Dashboard') { const item = items[0]; return <div key={section} className="nav-dashboard-link"><button aria-current={page === item.id ? 'page' : undefined} className={page === item.id ? 'nav-button active' : 'nav-button'} disabled={agreementFirst && (item.id === 'sellertray_billing' || item.id === 'setup')} title={agreementFirst && (item.id === 'sellertray_billing' || item.id === 'setup') ? 'Review the Master Agreement first' : undefined} onClick={() => navigate(item.id)}><span className="nav-button-icon"><NavIcon name={item.id} /></span><span className="nav-button-label">{item.label}</span></button></div>; }
          const collapsed = collapsedSections.has(section);
          return <div key={section} className="nav-group"><button className="nav-section-button" aria-expanded={!collapsed} onClick={() => toggleSection(section)}><span>{section}</span><span className={collapsed ? 'nav-chevron collapsed' : 'nav-chevron'}><ShellIcon name="chevron" /></span></button><div className={collapsed ? 'nav-group-items collapsed' : 'nav-group-items'}>{items.map((item) => <button key={item.id} aria-current={page === item.id ? 'page' : undefined} className={page === item.id ? 'nav-button active' : 'nav-button'} disabled={agreementFirst && (item.id === 'sellertray_billing' || item.id === 'setup')} title={agreementFirst && (item.id === 'sellertray_billing' || item.id === 'setup') ? 'Review the Master Agreement first' : undefined} onClick={() => navigate(item.id)}><span className="nav-button-icon"><NavIcon name={item.id} /></span><span className="nav-button-label">{item.label}</span></button>)}</div></div>;
        })}
      </nav>
      <div className="sidebar-foot"><div className="account-summary"><BusinessAvatar logoUrl={businessIdentity?.logoUrl ?? ''} fallback={accountInitial(session.user.email)} businessName={displayBusinessName} /><div><strong>{displayBusinessName}</strong><span>{title(business.role)} · {session.user.email ?? 'SellerTray account'}</span></div></div><button className="text-button" onClick={() => void signOut()}>Sign out</button></div>
    </aside>

    <main className="workspace">
      <header className="topbar">
        <div className="topbar-heading"><button className="mobile-menu-button" type="button" aria-label="Open navigation" aria-controls="merchant-navigation" aria-expanded={navOpen} onClick={() => setNavOpen(true)}><ShellIcon name="menu" /></button><div><p className="eyebrow">{displayBusinessName}</p><h1>{currentPageLabel}</h1><p className="topbar-context"><span className="context-dot" />{branch?.name ?? 'No active Branch'} <span aria-hidden="true">·</span> {title(business.role)}</p></div></div>
        <div className="topbar-actions"><Select label="Business" value={businessId} onChange={setBusinessId}>{managementBusinesses.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}</Select><Select label="Branch" value={branchId} onChange={setBranchId} disabled={!branches.length}>{branches.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}</Select><button className="icon-button compact-icon-button notification-bell-button" aria-label={unreadCount ? `Open notifications, ${unreadCount} unread` : 'Open notifications'} title="Notifications" onClick={() => navigate('notifications')}><ShellIcon name="bell" />{unreadCount > 0 ? <span className="notification-badge">{unreadCount > 99 ? '99+' : unreadCount}</span> : null}</button><button className="icon-button compact-icon-button" aria-label={dark ? 'Use light theme' : 'Use dark theme'} title={dark ? 'Use light theme' : 'Use dark theme'} onClick={() => setDark((value) => !value)}><ShellIcon name={dark ? 'sun' : 'moon'} /></button><button className="secondary-button refresh-button" disabled={loading} onClick={() => void refresh()}><ShellIcon name="refresh" />{loading ? 'Refreshing' : 'Refresh'}</button></div>
      </header>

      {error ? <div className="error-banner">{error}<button onClick={() => setError(null)}>Dismiss</button></div> : null}
      <section className="context-bar" aria-label="Current business context"><Context label="Business code" value={business.merchantCode || '—'} /><Context label="Branch access" value={branchAccess.loading ? 'Checking access…' : branchAccessLabel(branchAccess.access)} /><Context label="Active Branch" value={branch?.name ?? 'No active Branch'} /></section>
      {branchAccess.access?.accessMode === 'read_only' ? <section className="context-bar" aria-label="Branch access guidance">
        <span>{branchAccessLabel(branchAccess.access)}. {agreementFirst ? 'Review the current Master Agreement before Billing' : currentOnboarding?.status === 'ready' || branchAccess.access.recoveryAction !== 'review_billing' ? branchRecoveryLabel(branchAccess.access) : 'Verify the current commercial onboarding step'}.</span>
        {branchAccess.access.recoveryAction === 'review_billing' ? agreementFirst
          ? <button className="secondary-button" onClick={() => navigate('agreements')}>{onboardingGuidance?.nextAction === 'await_master_agreement_publication' ? 'View Agreement status' : 'Review Master Agreement'}</button>
          : currentOnboarding?.status === 'ready'
            ? <button className="secondary-button" onClick={() => void continueToBilling()}>Open Billing</button>
            : <button className="secondary-button" disabled={currentOnboarding?.status !== 'error'} onClick={() => void loadOnboarding(businessId, onboardingScope)}>{currentOnboarding?.status === 'error' ? 'Retry onboarding status' : 'Checking onboarding status…'}</button>
          : null}
      </section> : null}
      {branchAccess.access?.validUntil ? <p className="muted">Current access boundary: {new Date(branchAccess.access.validUntil).toLocaleString()}</p> : null}
      {pendingInvitationId ? <IncomingBusinessInvitations onMembershipChanged={loadBusinesses} /> : null}
      {COMMERCIAL_JOURNEY_PAGES.includes(page) ? <CommercialJourneyNavigation activePage={page} onNavigate={navigate} agreementFirst={agreementFirst} /> : null}
      {page === 'overview' && <DashboardOverview tenantId={business.id} currency={business.currency} go={navigate} openBranch={openBranchPage} />}
      {page === 'notifications' && <MerchantNotificationsManagement key={business.id} tenantId={business.id} unreadCount={unreadCount} onUnreadChanged={() => void loadUnreadCount(business.id)} />}
      {page === 'sales' && branch && <SalesManagement tenantId={business.id} branchId={branch.id} />}
      {page === 'sales' && !branch && <PageTable eyebrow="Sales" title="Choose a Branch" note="Select a Branch to review completed sales."><Empty title="No active Branch" body="Sales are reviewed within a Branch so transaction and stock context remain clear." /></PageTable>}
      {page === 'orders' && branch && <OrdersManagement tenantId={business.id} branchId={branch.id} currency={business.currency} />}
      {page === 'orders' && !branch && <PageTable eyebrow="Orders" title="Choose a Branch" note="Select a Branch to review open orders and POS drafts."><Empty title="No active Branch" body="Orders are reviewed within a Branch so fulfilment and transaction context remain clear." /></PageTable>}
      {page === 'customers' && <CustomersManagement tenantId={business.id} currency={business.currency} />}
      {page === 'returns' && branch && <ReturnsManagement tenantId={business.id} branchId={branch.id} />}
      {page === 'returns' && !branch && <PageTable eyebrow="Returns" title="Choose a Branch" note="Select a Branch to review completed returns."><Empty title="No active Branch" body="Returns are reviewed within a Branch so refund, UOM and restored-stock context remain clear." /></PageTable>}
      {page === 'inventory' && <InventoryManagement tenantId={business.id} branch={branch} branches={branches} />}
      {page === 'payments' && <PaymentsManagement tenantId={business.id} />}
      {commercialNavigationPending ? <article className="panel" role="status"><p className="muted">Checking the current commercial onboarding step…</p></article> : null}
      {page === 'sellertray_billing' && !commercialNavigationPending && <SellerTrayBillingManagement tenantId={business.id} onReviewOrderForm={() => navigate('agreements')} />}
      {page === 'cash' && <CashShiftsManagement tenantId={business.id} currency={business.currency} branches={branches} initialBranchId={branchId} />}
      {page === 'expenses' && <BusinessExpensesManagement tenantId={business.id} currency={business.currency} branches={branches} initialBranchId={branchId} />}
      {page === 'whatsapp' && <WhatsAppManagement tenantId={business.id} role={managementRole} branches={branches} connectionStatusHint={business.whatsappConnectionStatus} />}
      {page === 'reports' && <ReportCenter tenantId={business.id} currency={business.currency} branches={branches} go={navigate} openBranch={openBranchPage} />}
      {page === 'ai' && (branch ? <AiInsights tenantId={business.id} key={JSON.stringify([business.id,branch.id,session?.user.id])} branchId={branch.id} branchName={branch.name} accessRestricted={branchAccess.access?.accessMode === 'read_only'} /> : <p className="muted">Select an available Branch to use Ask SellerTray.</p>)}
      {page === 'purchasing' && <PurchasingManagement tenantId={business.id} currency={business.currency} />}
      {page === 'agreements' && <CommercialAgreementsManagement tenantId={business.id} onContinueToBilling={() => void continueToBilling()} />}
      {page === 'setup' && !commercialNavigationPending && <SetupSchedulingManagement key={business.id} tenantId={business.id} />}
      {managementPage && <ManagementPage page={page} tenantId={business.id} currency={business.currency} onBranchesChanged={refresh} />}
    </main>
  </div>;
}

function BusinessAvatar({ logoUrl, fallback, businessName }: { logoUrl: string; fallback: string; businessName: string }) {
  const [failed, setFailed] = useState(false);
  useEffect(() => { setFailed(false); }, [logoUrl]);
  if (!logoUrl || failed) return <span className="account-avatar">{fallback}</span>;
  return <span className="account-avatar"><img src={logoUrl} alt={`${businessName} logo`} onError={() => setFailed(true)} style={{ width: '100%', height: '100%', objectFit: 'contain', borderRadius: 'inherit' }} /></span>;
}
function CommercialJourneyNavigation({ activePage, onNavigate, agreementFirst }: { activePage: Page; onNavigate: (page: Page) => void; agreementFirst: boolean }) {
  const steps: Array<{ page: Page; label: string }> = [
    { page:'agreements', label:'1. Agreements' },
    { page:'sellertray_billing', label:'2. Billing' },
    { page:'setup', label:'3. Setup & Activation' },
  ];
  return <section className="commercial-journey" aria-label="SellerTray activation journey">
    <div className="commercial-journey-copy"><p className="eyebrow">SellerTray setup</p><strong>Complete the requirements for activation</strong><span>Agreement acceptance, payment and Branch setup remain governed steps.</span></div>
    <div className="commercial-journey-actions">{steps.map(step => <button key={step.page} type="button" className={activePage===step.page?'secondary-button active':'secondary-button'} aria-current={activePage===step.page?'step':undefined} disabled={agreementFirst && step.page !== 'agreements'} title={agreementFirst && step.page !== 'agreements' ? 'Review the Master Agreement first' : undefined} onClick={()=>onNavigate(step.page)}>{step.label}</button>)}</div>
  </section>;
}
function parseBusinessIdentity(value: unknown): BusinessIdentity {
  const row = value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
  return { name:String(row.name ?? ''), logoUrl:typeof (row.logoUrl ?? row.logo_url)==='string' ? String(row.logoUrl ?? row.logo_url) : '',currency:String(row.currency ?? 'NGN') };
}
function Select({ label, value, onChange, disabled, children }: { label: string; value: string; onChange: (value: string) => void; disabled?: boolean; children: ReactNode }) { return <label className="select-field"><span>{label}</span><SellerTraySelect value={value} onChange={(event) => onChange(event.target.value)} disabled={disabled}>{children}</SellerTraySelect></label>; }
function Context({ label, value }: { label: string; value: string }) { return <div><span>{label}</span><strong>{value}</strong></div>; }
function Heading({ eyebrow, title: heading, note }: { eyebrow: string; title: string; note?: string }) { return <div className="section-heading"><div><p className="eyebrow">{eyebrow}</p><h2>{heading}</h2></div>{note ? <p className="muted">{note}</p> : null}</div>; }
function PageTable({ eyebrow, title: heading, note, children }: { eyebrow: string; title: string; note: string; children: ReactNode }) { return <div className="page-stack"><Heading eyebrow={eyebrow} title={heading} note={note} /><article className="panel">{children}</article></div>; }
function Empty({ title: heading, body }: { title: string; body: string }) { return <div className="empty-state"><strong>{heading}</strong><p>{body}</p></div>; }
function Status({ title: heading, body, action }: { title: string; body: string; action?: ReactNode }) { return <div className="status-page"><div className="status-card"><SellerTrayMark large /><p className="eyebrow">SellerTray</p><h1>{heading}</h1><p>{body}</p>{action}</div></div>; }
function merchantRole(value: unknown): MerchantRole { return value === 'owner' || value === 'manager' || value === 'staff' ? value : 'staff'; }
function accountInitial(value: string | undefined): string { return value?.trim().charAt(0).toUpperCase() || 'S'; }
function title(value: string): string { return value ? value[0].toUpperCase() + value.slice(1) : value; }

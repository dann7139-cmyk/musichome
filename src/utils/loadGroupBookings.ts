import { supabase } from '../config/supabase';
import type { GroupBooking } from './groupStats';

export async function loadGroupBookings(groupId: string): Promise<GroupBooking[]> {
  const rows: GroupBooking[] = [];
  for (;;) {
    const { data, error } = await supabase.from('reservations')
      .select('status,payment_status,group_earnings,currency_code,event_date,event_time,event_city,hours_count')
      .eq('group_id', groupId).order('id').range(rows.length, rows.length + 499);
    if (error || !data) throw error ?? new Error('reservations');
    rows.push(...data);
    if (data.length < 500) return rows;
  }
}

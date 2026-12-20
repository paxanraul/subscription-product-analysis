-- Все серверные события приводим к часам UTC+3. Моменты без зоны
-- в users, adv_view_history и user_connection_logs уже в этом времени.
create macro cutoff() as timestamp '2026-09-29 00:00:00';
create macro pct(x,y) as round(100.0*x/nullif(y,0),2);
create macro hours(x) as (epoch(x)/3600);
create table accounts as
select id::int uid, role, created_at::timestamp reg, trial_used_at::timestamptz::timestamp+interval 3 hour marker
from users;
create table devices_m as
select user_id::int uid, os, lower(brand) brand, device_name model,
       hash(device_identifier) ident, device_identifier is not null has_id,
       case when length(fcm_push_token)>50 then sha256(fcm_push_token) end token
from devices where client_type='mobile' and os in ('android','ios');
create table subs as
select id::int sid, user_id::int uid,order_id,created_at::timestamp+interval 3 hour activated,
       expired_time::timestamptz::timestamp+interval 3 hour expires
from subscribe;
create table checkout as
select o.user_id::int uid, o.id oid, o.trial='t' trial, o.pre_payment='t' recurring,
       o.product_id::int pid, o.period_id::int period_id, o.status, t.status tx,
       o.created_at::timestamp+interval 3 hour placed,
       o.updated_at::timestamp+interval 3 hour finished,
       coalesce(o.status='paid' and t.status='completed' and o.amount::decimal(14,2)>0,false) success
from orders o left join transactions t on t.order_id=o.id;
create table payments as
select c.* from checkout c join accounts a using(uid) where success and role='client';
create table firsts as
select uid, min(finished) filter(trial) tr, min(finished) filter(not trial) paid,
       arg_min(pid,finished) filter(not trial) plan_id,
       arg_min(recurring,finished) filter(not trial) auto_pay,
       countif(trial) trials from payments group by uid;
create table paths as
select f.*, reg,marker, hours(paid-reg) age_h, hours(paid-tr) lag_h,
case when tr is null then 'no_trial' when tr>=paid then 'paid_first'
     when paid<tr+interval 72 hour then 'during_72h' else 'after_72h' end route
from firsts f join accounts using(uid) where paid is not null;
create table links as
select user_id::int uid, created_at::timestamp ts,subscribe_id::int sid
from user_connection_logs;
create table ads as select user_id::int uid, created_at::timestamp ts from adv_view_history;
create table free_path as
select p.uid,p.route,p.paid,p.tr,min(l.ts) first_free,count(distinct l.ts::date) active_days,
       hours(p.paid-min(l.ts)) wait_h
from paths p left join links l on l.uid=p.uid and l.sid is null
and l.ts>=p.reg and l.ts<least(p.paid,p.tr)
where p.reg>='2026-02-01' and p.age_h>=0
group by p.uid,p.route,p.paid,p.tr;
-- Семидневный исход только у аккаунтов с полным окном.
create table cohort as
select uid,reg,paid,tr, coalesce(paid>=reg and paid<reg+interval 7 day,false) bought7
from accounts left join firsts using(uid)
where role in ('client','guest') and reg>='2026-06-03' and reg<=cutoff()-interval 7 day;
create table activation as
select c.uid, c.reg,c.paid,c.tr,c.bought7,count(l.ts) attempts
from cohort c left join links l on c.uid=l.uid and l.ts>=c.reg and l.ts<c.reg+interval 1 hour and l.sid is null
where (paid is null or paid>=reg+interval 1 hour) and (tr is null or tr>=reg+interval 1 hour)
group by all;
create table failures as
with initial as (
select c.* from checkout c join accounts using(uid)
where role='client' and not recurring and not trial
qualify row_number() over(partition by uid order by placed,oid)=1)
select i.uid,i.placed,i.finished,p.paid, hours(p.paid-i.finished) recovered_h,
       hours(i.finished-i.placed) processing_h
from initial i left join firsts p using(uid)
where i.status='failed' and i.finished<=cutoff()-interval 7 day;
create table tokens as
select token from devices_m
where token is not null and uid is not null
group by token having count(distinct uid) between 2 and 10
and count(distinct (os,brand,model))=1 and count(model)=count(*) and count(brand)=count(*);
create table multi as
with seq as (
select distinct d.token,d.uid,f.tr,f.paid,a.reg from devices_m d join tokens using(token)
join firsts f using(uid) join accounts a using(uid) where f.tr is not null),
pairs as (
select *,lag(tr) over w prev_tr,lag(paid) over w prev_paid from seq
window w as (partition by token order by tr,uid))
select *,hours(tr-prev_tr) gap_h, hours(reg-prev_tr) new_h from pairs;

-- export scope
select role,count(*) accounts,count(marker) trial_markers,min(reg) first_reg,max(reg) last_reg,
       count(paid) buyers,count(tr) trial_users
from accounts left join firsts using(uid) group by role order by role;
-- export timestamps
with s as (select user_id::int uid,min(created_at::timestamptz)::timestamp start_utc from sessions group by uid)
select count(*) matched, round(median(hours(start_utc-reg)),5) session_minus_reg_h,
       countif(abs(hours(start_utc-reg)+3)<0.01) within_36s from s join accounts using(uid);
-- export quality
select (select count(*) from checkout) orders,
countif(status='paid') paid_orders,countif(status='paid' and not success) excluded,
countif(success) confirmed,countif(success and role='admin') admin_orders,
countif(success and trial and abs(hours(marker-finished))<0.01) trial_marker_within_36s,
countif(success and trial) trials,
countif(success and not trial and role='client' and finished<reg) negative_dates,
countif(success and not trial and role='client' and finished-interval 3 hour<reg) negative_without_shift
from checkout left join accounts using(uid);
-- export coverage
select strftime(ts,'%Y-%m') as ym, count(*) events,count(distinct l.uid) accounts,
       countif(l.sid is null) no_subscription,countif(l.sid is not null and s.uid=l.uid) sub_matched,
       min(ts) first_ts,max(ts) last_ts
from links l left join subs s using(sid) group by ym order by ym;
-- export joins
select 'links' as src,count(*) events,count(distinct x.uid) account_ids,countif(a.uid is null) unmatched,
       count(distinct x.ts::date) as active_days,min(ts) first_event,max(ts) last_event
from links x left join accounts a using(uid)
union all
select 'ads',count(*),count(distinct x.uid),countif(a.uid is null),count(distinct x.ts::date), min(ts),max(ts)
from ads x left join accounts a using(uid);
-- export purchase_paths
select coalesce(route,'total') route,count(*) buyers, countif(marker is not null) trial_flag,
       countif(auto_pay) pre_payment,countif(age_h<0) negative_age,
       round(median(age_h) filter(age_h>=0),2) median_h,
       countif(age_h between 0 and 1) within_hour, countif(age_h>=0 and age_h<24) under_day,
       countif(age_h>=168) week_plus,countif(age_h>=720) month_plus
from paths group by rollup(route) order by route;
-- export free_days
select coalesce(route,'total') route,count(*) buyers,count(first_free) observed,
       countif(wait_h<1) under_hour, countif(wait_h<24) under_day,countif(wait_h>=168) week_plus,
       round(quantile_cont(wait_h,0.25),2) q25_h, round(median(wait_h),2) median_h,
       round(quantile_cont(wait_h,0.75),2) q75_h,median(active_days) filter(first_free is not null) median_active_days,
       round(median(hours(least(tr,paid)-first_free)),2) median_to_first_upgrade_h
from free_path group by rollup(route) order by route;
-- export trial_window
select count(*) mature_trials,countif(paid<tr) paid_before,
       countif(paid>=tr and lag<72) during_trial, countif(lag between 72 and 73) at_expiry,
       countif(lag>=72 and lag<96) day4, countif(lag>=0 and lag<168) paid_7d,
       countif(lag>=0 and lag<720) paid_30d,
       countif(lag>=0 and lag<720 and auto_pay) pre_payment_30d,
       countif(lag>=168 and lag<720) days8_30
from (select f.tr,f.paid,hours(f.paid-f.tr) as lag,p.auto_pay from firsts f left join paths p using(uid)
      where f.tr<=cutoff()-interval 30 day);
-- export trial_duration
select count(*) trial_subs,round(median(hours(expires-activated)),2) median_h,
       countif(abs(hours(expires-activated)-72)<0.05) near_72h,
       count(distinct s.order_id) orders from subs s join payments p on s.order_id=p.oid and p.uid=s.uid where p.trial;
-- export plans
select name, count(*) first_buyers,countif(tr<paid) following_trial,
       countif(auto_pay) pre_payment, countif(tr is null) no_trial
from paths join product on id::int=plan_id group by name order by first_buyers desc;
-- export recovery
select count(*) failed_first, round(median(processing_h),2) median_processing_h,
countif(recovered_h<0) before_failure,countif(recovered_h>=0 and recovered_h<1) in_hour,
countif(recovered_h>=0 and recovered_h<24) in_day,countif(recovered_h>=0 and recovered_h<168) in_week,
countif(hours(paid-placed) between 0 and 24) within_day_of_order from failures;
-- export platforms
select case when os='ios' then 'iOS' when brand='huawei' then 'Huawei (Android)' else 'Other Android' end platform,
count(*) device_rows,count(distinct d.uid) accounts,count(distinct d.uid) filter(tr is not null) trials,
count(distinct d.uid) filter(paid is not null) buyers,count(distinct d.uid) filter(token is not null) with_token
from devices_m d left join firsts using(uid) group by platform order by platform;
-- export device_quality
with ids as (select os,ident,count(distinct uid) n,count(distinct model) models from devices_m where has_id group by all)
select os,count(*) identifiers,max(n) max_users,arg_max(models,n) models_on_largest from ids group by os order by os;
-- export trial_risk
select (select count(*) from firsts where trials>1) repeated_on_account,
(select count(distinct uid) from devices_m join firsts using(uid) where tr is not null and token is not null) covered,
(select count(*) from tokens) shared_tokens,
count(distinct token) filter(prev_tr is not null) multi_trial_tokens,
countif(prev_tr is not null) pairs,
countif(gap_h<24) under_day,countif(gap_h between 60 and 96) near_expiry,
countif(gap_h between 60 and 96 and new_h between 60 and 96 and prev_paid is null and paid is null) strict_pairs,
count(distinct token) filter(gap_h between 60 and 96 and new_h between 60 and 96 and prev_paid is null and paid is null) strict_tokens
from multi;
-- export activation
select coalesce(month_reg,'total') ym,
case when attempts=0 then '0' when attempts=1 then '1' when attempts<5 then '2-4' else '5+' end starts,
count(*) accounts,sum(bought7) buyers,pct(sum(bought7),count(*)) pct_7d
from (select *, strftime(reg,'%Y-%m') month_reg from activation) group by grouping sets ((month_reg,starts),(starts)) order by ym,starts;
-- export trial_peak
select count(*) after_trial,
       countif(abs(hours(p.placed-f.tr)-72)<1.0/60) placed_near_minute,
       countif(abs(hours(p.finished-f.tr)-72)<1.0/60) paid_near_minute,
       countif(p.finished<expires) before_expiry,countif(p.finished>=expires) after_expiry
from firsts f join payments p on p.uid=f.uid and p.finished=f.paid and not p.trial
join payments t on t.uid=f.uid and t.finished=f.tr and t.trial
join subs s on s.order_id=t.oid and s.uid=f.uid where f.tr<f.paid;
-- export repeat_purchase
with follow as (
select f.uid,f.paid,case when f.tr<f.paid then 'prior_trial' else 'direct' end path,
strftime(f.paid,'%Y-%m') ym,
exists(select 1 from payments p where p.uid=f.uid and not p.trial
       and p.finished>f.paid and p.finished<f.paid+interval 40 day) bought_again
from firsts f join payments o on f.uid=o.uid and o.finished=f.paid and not o.trial
where o.period_id=1 and o.pid=5 and f.paid<=cutoff()-interval 40 day)
select coalesce(ym,'total') as month_group,path,count(*) accounts,sum(bought_again) repeat_buyers,
       pct(sum(bought_again),count(*)) pct_40d
from follow group by grouping sets ((ym,path),(path)) order by month_group,path;
-- export ad_retention
with activity as (
select c.uid, c.reg,
       countif(ts<c.reg+interval 24 hour and sid is null) n,
       bool_or(ts>=c.reg+interval 24 hour) next_day
from cohort c join links l on l.uid=c.uid and ts>=c.reg and ts<c.reg+interval 48 hour
where (c.paid is null or c.paid>=c.reg+interval 24 hour) and (tr is null or tr>=c.reg+interval 24 hour)
group by c.uid,c.reg having n>=1),
views as (select a.uid, n,next_day,count(ts) k from activity a left join ads b
on a.uid=b.uid and b.ts>=a.reg and b.ts<a.reg+interval 24 hour group by all)
select case when n=1 then '1' when n<5 then '2-4' else '5+' end free_connections,
       case when k=0 then '0' when k=1 then '1' else '2+' end ad_events,
       count(*) accounts, sum(next_day) returners,pct(sum(next_day),count(*)) pct_d1
from views group by all order by 1,2;
-- export risk_patterns
with frequencies as (
select token,count(*) n_trials,countif(gap_h between 60 and 96 and new_h between 60 and 96 and prev_paid is null and paid is null) flags
from multi group by token)
select countif(n_trials>=3) at_least_three_trials,countif(flags>=2) serial_signals,
max(flags) max_signals_per_token, sum(flags) filter(flags>=2) serial_pairs
from frequencies;
-- export lite_followup
with initial as (
select f.uid,f.paid, strftime(f.paid,'%Y-%m') ym
from firsts f join payments o on f.uid=o.uid and o.finished=f.paid and not o.trial
join orders x on o.oid=x.id
where o.period_id=1 and o.pid=5 and f.paid<=cutoff()-interval 40 day
and x.amount::float=249 and x.provider_id='2'),
next_orders as (
select i.ym,i.uid,countif(c.success and c.finished<i.paid+interval 40 day) n_paid,
countif(c.status='failed') n_failed,countif(c.status='pending' and c.tx is null) n_missing,
count(c.oid) n_orders
from initial i left join checkout c on i.uid=c.uid and not c.trial and c.placed>=i.paid and c.placed<i.paid+interval 40 day
group by i.ym,i.uid)
select ym,count(*) buyers, countif(n_paid>0) repeat_buyers,pct(countif(n_paid>0),count(*)) pct_repeat,
countif(n_orders=0) no_next_order, countif(n_paid=0 and n_failed>0) failed_no_success,
countif(n_paid=0 and n_failed=0 and n_orders>0) other_no_success,
countif(n_paid=0 and n_orders>0 and n_missing=n_orders) only_pending_no_tx
from next_orders group by ym order by ym;
-- export free_split
select case when tr<paid then 'trial_first' else 'direct' end path,
count(*) buyers, count(first_free) observed,
round(median(hours(least(tr,paid)-first_free)),2) median_free_h,
round(median(wait_h),2) median_to_paid_h,
countif(hours(least(tr,paid)-first_free)<24) free_under_day,
countif(hours(least(tr,paid)-first_free)>=168) free_week_plus
from free_path group by 1 order by 1;
-- export risk_bands
select floor(gap_h/24)::int day_index,count(*) pairs,
       countif(new_h>=60 and new_h<=96) new_account_near_expiry
from multi where gap_h<168 group by day_index order by day_index;

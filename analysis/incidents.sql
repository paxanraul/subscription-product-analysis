-- Клиентское время локальное. Интервалы считаются внутри одного файла,
-- к серверной части присоединяемся по аккаунту без привязки к часовой зоне.
create table traffic_days as
select s.uid,s.ts::date as dt,max(used)/1048576.0 mib,
       max(lim)/1048576.0 max_limit,min(lim)/1048576.0 min_limit,
       bool_or(used>=lim) exhausted,count(*) observations
from samples s join accounts a using(uid) left join firsts f using(uid)
where a.role in ('guest','client') and f.uid is null
group by all;
create table traffic_months as
select uid,strftime(dt,'%Y-%m') ym,count(*) n_days,sum(mib) observed_mib
from traffic_days group by all;
create table outcomes as
select *,case when retry='none' then 'no_recent_result'
              when retry='config400' then 'after_400'
              when retry='timeout' then 'after_timeout'
              when retry='ok' then 'after_success'
              else 'after_other_error' end context
from attempts;

-- export zip_summary
select * from zip_stats order by metric;
-- export incidents
select count(*) folders,count(a.uid) matched,sum(logs) app_logs,sum(android) android,sum(ios) ios,
       countif(dns>0) dns_accounts,countif(rewards>0) rewarded_accounts,countif(reward_errors>0) reward_error_accounts,
       count(paid) buyers, count(tr) trials,countif(role='guest') guests,
       countif(ads_n>0) ad_accounts,countif(connections>0) connected_accounts
from folders left join accounts a using(uid) left join firsts using(uid)
left join (select uid,count(*) ads_n from ads group by uid) using(uid)
left join (select uid,count(*) connections from links group by uid) using(uid);
-- export outcomes
select outcome,count(*) attempts,count(distinct uid) accounts,countif(dns) dns_before,
       round(median(seconds),2) median_seconds
from outcomes group by outcome order by attempts desc;
-- export retries
select context,count(*) attempts,count(distinct uid) accounts,
       countif(outcome='ok') success, countif(outcome='unknown') unresolved,
       countif(outcome='config400') error_400,countif(outcome='timeout') timeouts,
       pct(countif(outcome='config400'),count(*)) pct_400,
       pct(countif(outcome='timeout'),count(*)) pct_timeout
from outcomes group by context order by context;
-- export paired_retries
with individual as (
select uid,context, avg((outcome='config400')::int) error_rate from outcomes group by uid,context)
select count(*) paired_accounts,round(100*avg(b.error_rate),2) baseline_pct,
       round(100*avg(r.error_rate),2) after_400_pct,countif(r.error_rate>b.error_rate) worse
from individual b join individual r using(uid)
where b.context='no_recent_result' and r.context='after_400';
-- export ad_delay
select ad,count(*) attempts,count(distinct uid) accounts,
       countif(outcome='ok') successes,
       round(median(seconds) filter(outcome='ok'),2) median_s,
       round(quantile_cont(seconds,0.9) filter(outcome='ok'),2) p90_s
from attempts group by ad order by ad;
-- export paired_delay
with per_user as (
select uid,median(seconds) filter(ad) with_ad,median(seconds) filter(not ad) without_ad
from attempts where outcome='ok' group by uid)
select count(*) paired_accounts,round(median(with_ad),2) with_ad_s,
       round(median(without_ad),2) without_ad_s,round(median(with_ad-without_ad),2) median_delta_s,
       countif(with_ad>without_ad) slower
from per_user where with_ad is not null and without_ad is not null;
-- export traffic_coverage
select count(*) snapshots,count(distinct s.uid) folders, min(ts) first_ts,max(ts) last_ts,
       countif(lim=524288000) baseline_snapshots,countif(f.uid is null and a.uid is not null) no_order_snapshot,
       count(distinct s.uid) filter(f.uid is null and a.uid is not null) never_paid
from samples s left join accounts a using(uid) left join firsts f using(uid);
-- export traffic_days
select count(*) user_days, count(distinct uid) accounts,countif(mib>0) nonzero,countif(exhausted) hit_current,
       countif(max_limit>500) raised_limit,countif(min_limit=500) seen_base,
       round(median(mib),2) median_mib,round(quantile_cont(mib,.75),2) p75_mib,
       round(quantile_cont(mib,.9),2) p90_mib,round(max(mib),2) max_mib
from traffic_days;
-- export limits
select threshold, count(*) user_days,countif(mib>=threshold) reached,
       pct(countif(mib>=threshold),count(*)) pct_days,
       count(distinct uid) filter(mib>=threshold) affected_accounts,
       countif(max_limit=500) base_days,countif(max_limit=500 and mib>=threshold) base_reached
from traffic_days cross join (values (250),(400),(500),(600),(750),(1024)) t(threshold)
group by threshold order by threshold;
-- export months
select ym,count(*) accounts,max(n_days) most_days,countif(n_days>=28) covered_28,
       round(max(observed_mib)/1024,2) largest_proxy_gib,
       countif(observed_mib>=15360) over_15gib
from traffic_months group by ym order by ym;
-- export switching
with flagged as (
select distinct uid from multi where gap_h between 60 and 96 and new_h between 60 and 96
and prev_paid is null and paid is null)
select countif(logouts>0) logout_accounts,countif(trial_pages>0) trial_screen_accounts,
countif(logouts>0 and trial_pages>0) both_markers,countif(switches>0) trial_within_hour,
count(flagged.uid) linked_flags from folders left join flagged using(uid);
-- export paired_timeouts
with individual as (
select uid,context, avg((outcome='timeout')::int) error_rate from outcomes group by uid,context)
select count(*) paired_accounts,round(100*avg(b.error_rate),2) baseline_pct,
       round(100*avg(r.error_rate),2) after_timeout_pct,countif(r.error_rate>b.error_rate) worse
from individual b join individual r using(uid)
where b.context='no_recent_result' and r.context='after_timeout';

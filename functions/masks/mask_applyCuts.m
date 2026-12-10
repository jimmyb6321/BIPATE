function EEG = mask_applyCuts(EEG, cfg)

% Author: Mika Hess, Modified by: James Barlow
% Created: 08/19/2026
% Last updated: 11/24/2026

% The only step that removes data: cuts masked epochs/segments/channels and logs what was removed

% IN:   EEG = EEGLAB struct with EEG.masks set by earlier steps
%       cfg = configuration struct (sessionID, paths.data_out, artifact.minKeptSec = shortest kept piece in s, [] = off)

% OUT:  EEG = cut EEG struct, keep-masks reset to all true at the new size
%           EEG.etc.cutMasks.rejection<n> = what this call removed (epoch indices or [start end] sample ranges);
%               for segment cuts also .sources = the EEG.masks.seg.source it was built from (pre-cut sample
%               indices; EEG.masks.seg.source is then reset, since those indices no longer fit the data)
%           EEG.etc.removal_log = running totals: epochs_removed, segments_removed_samples, channels_removed,
%                                 short_pieces_dropped (kept pieces under artifact.minKeptSec that were cut too),
%                                 events_dropped (events inside Segmentation cuts, see dropSegmentedEvents)
%           EEG.etc.originalEvent = events before any cut
%           EEG.etc.sample_map_editable, EEG.etc.peripheral.data = cut with the data so they stay aligned with it
%               (EEG.etc.sample_map_original stays whole: it is the uncut reference)
arguments
    EEG (1,1) struct
    cfg (1,1) struct
end

checkPrerequisites(EEG, 'applyCuts');   % what must run first is listed in jobs.json
isEpoched = EEG.trials > 1;

 if ~isfield(EEG, 'masks')
    error('No masks have been created/saved!');
end
    
if all(EEG.masks.epoch.keepMask) && all(EEG.masks.chan.keepMask) && all(EEG.masks.seg.keepMask)
    error('No channels or segments to cut!');
end

% keep a copy of the original events
if ~isfield(EEG.etc, 'originalEvent')
    EEG.etc.originalEvent = EEG.event;
end

% audit trail: one rejection<n> entry per call
if ~isfield(EEG.etc, 'cutMasks')
    EEG.etc.cutMasks = struct();
end
rejectionNum = numel(fieldnames(EEG.etc.cutMasks)) + 1;
rejectionFieldName = sprintf('rejection%d', rejectionNum);
if isEpoched
    badEpochs = find(~EEG.masks.epoch.keepMask);
    if ~isempty(badEpochs)
        numRemovedEpochs = numel(badEpochs);
        EEG.etc.cutMasks.(rejectionFieldName) = struct('type', 'epoch', 'removedIndices', badEpochs(:));
        EEG = pop_rejepoch(EEG, badEpochs, 0);
        % running total for QC
        if ~isfield(EEG.etc, 'removal_log')
            EEG.etc.removal_log = struct();
        end
        if ~isfield(EEG.etc.removal_log, 'epochs_removed')
            EEG.etc.removal_log.epochs_removed = 0;
        end
        EEG.etc.removal_log.epochs_removed = EEG.etc.removal_log.epochs_removed + numRemovedEpochs;
        EEG.masks.epoch.keepMask = true(1, EEG.trials);   % reset to the new trial count
    end
else

    if any(~EEG.masks.seg.keepMask)
        [EEG, nShort] = dropShortPieces(EEG, cfg);   % optional: kept slivers between cuts are cut too
        keepBefore = logical(EEG.masks.seg.keepMask(:)');   % 1 x pnts before the cut, true = kept
        pntsBefore = EEG.pnts;
        [EEG, nDropped] = dropSegmentedEvents(EEG);   % events in Segmentation cuts are deleted (copies in originalEvent)
        EEG = shiftEvents(EEG);   % events left in other cuts (artifact rejection) move to the nearest kept sample

        runner = diff([false ~EEG.masks.seg.keepMask false]);
        rejStart = find(runner == 1);
        rejEnd = find(runner == -1) - 1;
        numRemovedSamples = sum(EEG.masks.seg.keepMask == 0);
        segSources = struct();
        if isfield(EEG.masks.seg, 'source'), segSources = EEG.masks.seg.source; end
        EEG.etc.cutMasks.(rejectionFieldName) = struct('type', 'segment', 'removedRanges', [rejStart(:) rejEnd(:)], ...
            'sources', segSources);
        EEG = eeg_eegrej(EEG, [rejStart(:) rejEnd(:)]);
        EEG = dropEdgeBoundaries(EEG);   % a cut at the very start/end leaves a boundary with no data on one side
        EEG = cutSideTracks(EEG, keepBefore, pntsBefore);   % sample_map_editable + peripheral.data follow the cut
        % running total for QC
        if ~isfield(EEG.etc, 'removal_log')
            EEG.etc.removal_log = struct();
        end
        if ~isfield(EEG.etc.removal_log, 'segments_removed_samples')
            EEG.etc.removal_log.segments_removed_samples = 0;
        end
        EEG.etc.removal_log.segments_removed_samples = EEG.etc.removal_log.segments_removed_samples + numRemovedSamples;
        if ~isfield(EEG.etc.removal_log, 'short_pieces_dropped')
            EEG.etc.removal_log.short_pieces_dropped = 0;
        end
        EEG.etc.removal_log.short_pieces_dropped = EEG.etc.removal_log.short_pieces_dropped + nShort;
        if ~isfield(EEG.etc.removal_log, 'events_dropped')
            EEG.etc.removal_log.events_dropped = 0;
        end
        EEG.etc.removal_log.events_dropped = EEG.etc.removal_log.events_dropped + nDropped;
        EEG.masks.seg.keepMask = true(1, EEG.pnts);        % reset to the new sample count
        EEG.masks.seg.source = struct();                   % old indices are saved in cutMasks.<rejection>.sources
    end
end
% channels
if isfield(EEG.masks, 'chan') && ~all(EEG.masks.chan.keepMask)
    chanLabs = {EEG.chanlocs(~EEG.masks.chan.keepMask).labels};
    EEG = pop_select(EEG, 'nochannel', find(~EEG.masks.chan.keepMask) );
    EEG.masks.chan.keepMask = true(EEG.nbchan, 1);
    if ~isfield(EEG.etc, 'removal_log')
        EEG.etc.removal_log = struct();
    end
    if ~isfield(EEG.etc.removal_log, 'channels_removed')
        EEG.etc.removal_log.channels_removed = [];
    end
    EEG.etc.removal_log.channels_removed = [EEG.etc.removal_log.channels_removed, chanLabs];
end
EEG = eeg_checkset(EEG, 'eventconsistency');
EEG.etc.processing_log{end+1} = sprintf('Data masks cut %s', string(datetime('now')));
[cutTag, roundSuffix] = stepRound(EEG, 'maskCut');
EEG.etc.processing_done{end+1} = cutTag;
savePath = fullfile(cfg.paths.data_out);
if ~isfolder(savePath), mkdir(savePath); end
EEG.setname = [char(cfg.sessionID) '_maskCut' roundSuffix];
EEG = saveStep(EEG, 'filename', [char(cfg.sessionID) '_maskCut' roundSuffix '.set'], ...
    'filepath', char(savePath), 'savemode', 'onefile', 'version', '7.3');
notifyDone('Bad channel/segement/epoch masks cut from data!')
end

% IN:  EEG with EEG.masks.seg.keepMask (1 x pnts, true = keep), cfg.artifact.minKeptSec (s; missing/empty/0 = off)
% OUT: EEG with every kept run shorter than minKeptSec set to false in keepMask; nShort = how many runs that was.
%      Cuts are never shortened or merged (short cuts are often spike removal). If every kept run is short, nothing
%      is dropped (a warning says so) rather than cutting the whole recording.
function [EEG, nShort] = dropShortPieces(EEG, cfg)
    nShort = 0;
    if ~isfield(cfg, 'artifact') || ~isfield(cfg.artifact, 'minKeptSec') || isempty(cfg.artifact.minKeptSec) ...
            || ~isfinite(cfg.artifact.minKeptSec) || cfg.artifact.minKeptSec <= 0
        return
    end
    minLen = round(cfg.artifact.minKeptSec * EEG.srate);       % shortest kept run, in samples
    keep = logical(EEG.masks.seg.keepMask(:)');
    edges = diff([false keep false]);                         % +1 = kept run starts, -1 = ends (one past)
    runStart = find(edges == 1);
    runLen = find(edges == -1) - runStart;
    isShort = runLen < minLen;
    if ~any(isShort), return; end
    if all(isShort)
        warning('mask_applyCuts:allShort', 'Every kept piece is shorter than %g s; none were dropped.', cfg.artifact.minKeptSec);
        return
    end
    for r = find(isShort)
        keep(runStart(r):runStart(r) + runLen(r) - 1) = false;
    end
    nShort = sum(isShort);
    EEG.masks.seg.keepMask = keep;
    fprintf('Apply cuts: dropped %d kept piece(s) shorter than %g s (%.1f s of data).\n', nShort, cfg.artifact.minKeptSec, sum(runLen(isShort)) / EEG.srate);
end

% IN:  EEG with EEG.masks.seg.keepMask (1 x pnts, true = keep) and, if Segmentation ran,
%      EEG.masks.seg.source.segmentation (column of sample indices walkSeg cut)
% OUT: EEG without the non-boundary events that sit in samples cut by Segmentation; nDropped = how many.
%      Segmentation throws away whole stretches of the recording, so moving their events onto the nearest kept
%      sample (shiftEvents) would pile them up at the edges of what is kept. They stay in EEG.etc.originalEvent.
%      Events in cuts from other sources (artifact rejection) are left here for shiftEvents.
function [EEG, nDropped] = dropSegmentedEvents(EEG)
    nDropped = 0;
    if isempty(EEG.event) || ~isfield(EEG.masks.seg, 'source') || ~isfield(EEG.masks.seg.source, 'segmentation')
        return
    end
    idx = EEG.masks.seg.source.segmentation(:);
    idx = idx(idx >= 1 & idx <= EEG.pnts);
    segCut = false(1, EEG.pnts);                    % true = sample Segmentation cut and still cut now
    segCut(idx) = true;
    segCut = segCut & ~logical(EEG.masks.seg.keepMask(:)');
    lat = min(max(round([EEG.event.latency]), 1), EEG.pnts);   % event latencies as sample indices
    isBound = strcmpi({EEG.event.type}, 'boundary');
    drop = segCut(lat) & ~isBound;
    EEG.event(drop) = [];
    nDropped = nnz(drop);
    if nDropped > 0
        fprintf('Apply cuts: removed %d event(s) inside Segmentation cuts (kept in EEG.etc.originalEvent).\n', nDropped);
    end
end

% IN:  EEG straight after eeg_eegrej
% OUT: EEG without boundary events before the first or after the last sample (eeg_eegrej leaves one at 0.5 or
%      pnts + 0.5 when a cut touches the start or end; there is no data on the other side, so it marks nothing)
function EEG = dropEdgeBoundaries(EEG)
    if isempty(EEG.event), return; end
    lat = [EEG.event.latency];
    edge = strcmpi({EEG.event.type}, 'boundary') & (lat < 1 | lat > EEG.pnts);
    EEG.event(edge) = [];
end

% IN:  EEG straight after eeg_eegrej; keepBefore = 1 x pntsBefore logical keep mask the cut used;
%      pntsBefore = number of samples before the cut
% OUT: EEG.etc.sample_map_editable (made from sample_map_original if missing, as downsample_max does) and
%      EEG.etc.peripheral.data cut with the same mask, so both stay sample-aligned with EEG.data.
%      Peripheral data at its own rate (.srate) is cut by time; one whose length doesn't fit the pre-cut
%      recording is left as it is, with a warning.
function EEG = cutSideTracks(EEG, keepBefore, pntsBefore)
    if ~isfield(EEG.etc, 'sample_map_editable') || numel(EEG.etc.sample_map_editable) ~= pntsBefore
        if isfield(EEG.etc, 'sample_map_original') && numel(EEG.etc.sample_map_original) == pntsBefore
            EEG.etc.sample_map_editable = EEG.etc.sample_map_original(:);
        else
            if isfield(EEG.etc, 'sample_map_original')
                warning('mask_applyCuts:sampleMap', ['sample_map_original does not match the data length; ' ...
                    'sample_map_editable starts at 1..pnts, so it no longer points at original samples.']);
            end
            EEG.etc.sample_map_editable = (1:pntsBefore)';
        end
    end
    EEG.etc.sample_map_editable = EEG.etc.sample_map_editable(keepBefore);   % [pnts x 1] original index per sample

    if ~isfield(EEG.etc, 'peripheral') || ~isstruct(EEG.etc.peripheral) || isempty(EEG.etc.peripheral) ...
            || ~isfield(EEG.etc.peripheral, 'data') || isempty(EEG.etc.peripheral.data)
        return
    end
    pData = EEG.etc.peripheral.data;                 % [nPeriph x samples]
    pRate = EEG.srate;
    if isfield(EEG.etc.peripheral, 'srate') && ~isempty(EEG.etc.peripheral.srate), pRate = EEG.etc.peripheral.srate; end
    nP = size(pData, 2);
    if abs(nP - round(pntsBefore * pRate / EEG.srate)) > 1
        warning('mask_applyCuts:peripheral', ['EEG.etc.peripheral.data has %d samples but the recording before ' ...
            'this cut had %d at %g Hz (peripheral at %g Hz), so it was left uncut.'], nP, pntsBefore, EEG.srate, pRate);
        return
    end
    pIdx = min(pntsBefore, floor((0:nP-1) * EEG.srate / pRate) + 1);   % EEG sample each peripheral sample falls in
    EEG.etc.peripheral.data = pData(:, keepBefore(pIdx));
end

% moves events that sit inside a cut to the nearest kept sample (first half of a gap -> before, second half -> after)
function EEG = shiftEvents(EEG)
    if isempty(EEG.event), return; end   % nothing to move (e.g. synthetic data with no events)
    noBound = ~strcmpi({EEG.event.type}, 'boundary');
    eventLat = cell2mat({EEG.event(noBound).latency});
    
    segsMask = EEG.masks.seg.keepMask;

    idx = find(noBound);


    for i = 1:numel(eventLat)
        thisLat = round(eventLat(i));
    
        if thisLat < 1 || thisLat > numel(segsMask), continue; end
        if segsMask(thisLat), continue; end          % already in a kept region
    
        prv = find(segsMask(1:thisLat), 1, 'last');  % last kept sample before
        nxtRel = find(segsMask(thisLat:end), 1);     % first kept sample after
        if isempty(nxtRel), nxt = []; else, nxt = thisLat + nxtRel - 1; end
    
        if isempty(prv) && isempty(nxt)
            continue;                                 % nothing kept anywhere
        elseif isempty(prv)
            EEG.event(idx(i)).latency = nxt;          % cut runs to the start of file
        elseif isempty(nxt)
            EEG.event(idx(i)).latency = prv;          % cut runs to the end of file
        else
            gapStart = prv + 1;
            gapEnd   = nxt - 1;
            if thisLat <= (gapStart + gapEnd) / 2
                EEG.event(idx(i)).latency = prv;
            else
                EEG.event(idx(i)).latency = nxt;
            end
        end
    end
    


end
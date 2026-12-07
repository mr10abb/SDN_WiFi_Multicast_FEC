function results = run_journal1_matlab_benchmarks()
%RUN_JOURNAL1_MATLAB_BENCHMARKS Headless CLI batch runner for Journal 1 MATLAB suite.
%
%   Usage from Linux / macOS / Windows terminal:
%       matlab -batch "run_journal1_matlab_benchmarks"
%
%   Executes the full Monte Carlo validation suite, generates all 6 proof
%   figures (`.png` + `.pdf`), and exports the CSV/MAT reference datasets in
%   `matlab/results/` for downstream NS-3 validation (Tasks 5 and 6).

    this_dir = fileparts(mfilename('fullpath'));
    addpath(this_dir);
    [results, ~] = run_journal1_model('ShowFigures', false, ...
                                      'SaveResults', true, ...
                                      'RunMonteCarlo', true);
end

